classdef EPRCCheck < handle
    %EPRCCHECK Periodic test pulses during a recording: Rs, Rm, Cm (VC) or Rin, tau, Cm (IC).
    %
    %   rc = EPRCCheck(Acquisition=acq, Amplifiers=amps, Channels=[1 2], Period=10);
    %   acq.DataAvailableFcn = @(x, first, a) rc.addBlock(x, first, a);   % (EPRig chains it)
    %   rc.start();  ...  rc.stop();
    %   rc.Results      % latest result per channel (as EPScope.Results)
    %
    %   Every Period seconds it plays a burst of Pulses test pulses (the scope's
    %   pulse: PulseVCmV in voltage clamp, PulseICpA in current clamp, PulseMs
    %   long, one every 3 x PulseMs) on each channel's command, then reads the
    %   responses from the recorded data, averages them and analyses them with
    %   analyzeTestPulse, as the scope does. Each check is logged as an
    %   "rccheck" event with its results, and UpdateFcn(rc) is called.
    %
    %   Alignment: the burst's onset is found in the recording from the
    %   amplifier's command readout (in VC the secondary output's membrane
    %   potential, in IC its membrane current) when that output is recorded,
    %   so the analysis is sample-exact. Otherwise the logged scan is used
    %   (good to a few ms), refined in VC by the capacitive transient.
    %   The check needs the channel's primary output to be recorded.
    %   Suspend while something else uses the command outputs (a protocol):
    %   the check then skips, and releases its output task.

    properties
        Acquisition = []                  % EPAcquisition (recording)
        Amplifiers = MultiClamp700B.empty
        Channels (1,:) double = []        % MultiClamp channels to check
        Period (1,1) double {mustBePositive} = 10    % s between checks
        Pulses (1,1) double {mustBeInteger, mustBePositive} = 5
        PulseVCmV (1,1) double = 5
        PulseICpA (1,1) double = -50
        PulseMs (1,1) double {mustBePositive} = 10
        UpdateFcn = []                    % f(rc) after each check is analysed
        Config = []                       % rigConfig(); [] = read at start
    end

    properties (SetAccess = private)
        IsRunning (1,1) logical = false
        Suspended (1,1) logical = false
        Results = struct([])              % latest per channel
        History = struct("time", {}, "channel", {}, "mode", {}, "Rt", {}, "Rs", {}, "Rm", {}, "Cm", {}, "baseline", {})
        Count (1,1) double = 0            % checks played
        LastError = []
        Stimulator = []
    end

    properties (Access = private)
        Timer = []
        NextTic = []
        T0 = []
        Pending = struct("scan", {}, "chans", {}, "modes", {}, "steps", {}, "n", {})
        Buf = []                          % recent raw volts, all AI columns
        BufFirst = 0                      % absolute scan of Buf(1, :)
        Cols = struct("ao", strings(1, 0), "chans", [])
    end

    properties (Constant)
        BufferSeconds = 4
    end

    methods
        function obj = EPRCCheck(opts)
            arguments
                opts.?EPRCCheck
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function start(obj)
            %START Begin checking (first check after one Period... or 1 s).
            if obj.IsRunning, return; end
            obj.IsRunning = true; obj.Count = 0; obj.LastError = [];
            obj.Pending = obj.Pending([]); obj.Buf = []; obj.BufFirst = 0;
            obj.T0 = tic;
            obj.NextTic = 1;                         % s after start
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.05, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.tick(), Name="EPRCCheck");
            start(obj.Timer);
        end

        function stop(obj)
            obj.IsRunning = false;
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = [];
            obj.release();
        end

        function suspend(obj, tf)
            %SUSPEND Skip checks (and free the command outputs) while tf is true.
            obj.Suspended = tf;
            if tf, obj.release(); else, obj.NextTic = toc(obj.T0) + 1; end
        end

        function checkNow(obj)
            %CHECKNOW Play a check at the next timer tick.
            if obj.IsRunning, obj.NextTic = 0; end
        end

        function addBlock(obj, x, first, acq)
            %ADDBLOCK EPAcquisition.DataAvailableFcn: keep recent data, analyse finished checks.
            if isempty(obj.Buf) || first ~= obj.BufFirst + size(obj.Buf, 1) || size(obj.Buf, 2) ~= size(x, 2)
                obj.Buf = x; obj.BufFirst = double(first);
            else
                obj.Buf = [obj.Buf; x];
            end
            keep = round(obj.BufferSeconds * acq.Rate);
            if size(obj.Buf, 1) > keep
                cut = size(obj.Buf, 1) - keep;
                obj.Buf(1:cut, :) = []; obj.BufFirst = obj.BufFirst + cut;
            end
            last = obj.BufFirst + size(obj.Buf, 1);
            k = 1;
            while k <= numel(obj.Pending)
                p = obj.Pending(k);
                if p.scan + p.n + round(0.35 * acq.Rate) <= last         % the output can start up to ~0.25 s late
                    try
                        obj.analyse(p, acq);
                    catch e
                        obj.LastError = e;
                    end
                    obj.Pending(k) = [];
                elseif p.scan < obj.BufFirst
                    obj.Pending(k) = [];             % fell out of the buffer
                else
                    k = k + 1;
                end
            end
        end

        function delete(obj)
            obj.stop();
        end
    end

    methods (Access = private)
        function tick(obj)
            if ~isvalid(obj) || ~obj.IsRunning, return; end
            a = obj.Acquisition;
            if isempty(a) || ~a.IsRunning || obj.Suspended, return; end
            if toc(obj.T0) < obj.NextTic, return; end
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator) && obj.Stimulator.isBusy(), return; end
            obj.NextTic = toc(obj.T0) + obj.Period;
            try
                obj.play();
            catch e
                obj.LastError = e;
            end
        end

        function play(obj)
            c = obj.Config; if isempty(c), c = rigConfig(); end
            a = obj.Acquisition;
            fs = a.Rate;
            nStep = round(obj.PulseMs / 1000 * fs);
            cyc = 3 * nStep;
            n = cyc * obj.Pulses + 2;                 % first and last samples at idle
            chans = []; ao = strings(1, 0); modes = strings(1, 0); steps = []; W = zeros(n, 0);
            for ch = obj.Channels
                w = c.amp([c.amp.channel] == ch);
                amp = obj.Amplifiers([obj.Amplifiers.Channel] == ch);
                if isempty(w) || w.aoCommand == "" || isempty(amp), continue; end
                [mode, sens] = ampState(amp(1), w);
                switch mode
                    case "VC", stepSI = obj.PulseVCmV * 1e-3;
                    case "IC", stepSI = obj.PulseICpA * 1e-12;
                    otherwise, continue
                end
                v = stepSI / sens;
                if ~isfinite(v) || abs(v) > 10, continue; end
                col = zeros(n, 1);
                for k = 1:obj.Pulses
                    i0 = 1 + (k - 1) * cyc + nStep;   % after one step-length of baseline
                    col(i0 + 1 : i0 + nStep) = v;
                end
                chans(end+1) = ch; ao(end+1) = w.aoCommand; modes(end+1) = mode; steps(end+1) = stepSI; %#ok<AGROW>
                W(:, end+1) = col; %#ok<AGROW>
            end
            if isempty(chans), return; end
            if isempty(obj.Stimulator) || ~isvalid(obj.Stimulator) || ~isequal(obj.Cols.ao, ao)
                obj.release();
                obj.Stimulator = EPStimulator(Acquisition=a, AOChannels=ao, Verbose=false);
                obj.Stimulator.prepare();
                obj.Cols.ao = ao;
            end
            obj.Cols.chans = chans;
            obj.Stimulator.play(W, "RC check", struct("channels", chans, "modes", modes, "steps", steps, ...
                "pulses", obj.Pulses, "pulseMs", obj.PulseMs));
            scan = a.currentScanEstimate();            % after start returns (the output may lag it by tens of ms)
            obj.Count = obj.Count + 1;
            % first pulse onset (absolute scan) if the burst started at "scan"
            obj.Pending(end+1) = struct("scan", scan + 1 + nStep, "chans", chans, "modes", modes, ...
                "steps", steps, "n", cyc * obj.Pulses);
        end

        function analyse(obj, p, acq)
            fs = acq.Rate;
            nStep = round(obj.PulseMs / 1000 * fs);
            cyc = 3 * nStep;
            h = acq.ChannelHistory;
            ch = h(end).channels;
            if iscell(ch), ch = [ch{:}]; end
            out = struct([]);
            for j = 1:numel(p.chans)
                c = p.chans(j); mode = p.modes(j); stepSI = p.steps(j);
                pri = find([ch.amplifierChannel] == c & startsWith([ch.signal], "primary"), 1);
                if isempty(pri), continue; end
                cmdUnits = "mV"; if mode == "IC", cmdUnits = "pA"; end
                sec = find([ch.amplifierChannel] == c & startsWith([ch.signal], "secondary") & [ch.units] == cmdUnits, 1);
                onset = double(p.scan);                     % expected onset of pulse 1 (absolute)
                aligned = "logged scan";
                win = (onset - round(0.05 * fs)) : (onset + round(0.25 * fs));   % the output can start late
                rows = win - obj.BufFirst + 1;
                rows = rows(rows >= 1 & rows <= size(obj.Buf, 1));
                if ~isempty(sec)
                    v = double(obj.Buf(:, sec)) * ch(sec).scale;
                    pre = obj.Buf(max(1, rows(1) - nStep):rows(1), sec) * ch(sec).scale;
                    base = median(pre);
                    half = base + stepSI / siPerUnit(ch(sec).units) / 2;
                    s = sign(stepSI);
                    hit = find(s * (v(rows) - half) > 0, 1);
                    if ~isempty(hit)
                        i = rows(hit); f = 0;
                        if i > 1, f = (half - v(i - 1)) / (v(i) - v(i - 1)); end   % to a fraction of a sample
                        onset = i - 1 + f + obj.BufFirst - 1; aligned = "command readout";
                    end
                elseif mode == "VC"
                    y = obj.Buf(rows, pri);
                    dy = sign(stepSI) * diff(y);
                    k = find(dy > 0.5 * max(dy), 1);        % the first pulse's capacitive transient
                    if ~isempty(k), onset = rows(k + 1) + obj.BufFirst - 1; aligned = "transient"; end
                end
                % the pulses, resampled so each step edge sits exactly at sample nStep + 1
                % (the output clock is not locked to the recording's, so edges fall between samples)
                si = siPerUnit(ch(pri).units) * ch(pri).scale;
                segs = zeros(cyc, obj.Pulses);
                nb = size(obj.Buf, 1);
                for k = 1:obj.Pulses
                    pos = onset + (k - 1) * cyc + ((1:cyc)' - nStep - 1) - obj.BufFirst + 1;
                    if pos(1) < 1 || pos(end) > nb, segs = []; break; end
                    segs(:, k) = interp1((1:nb)', double(obj.Buf(:, pri)), pos, "linear") * si;
                end
                if isempty(segs), continue; end
                avg = mean(segs, 2);
                q = analyzeTestPulse(avg, fs, nStep, nStep, stepSI, mode);
                r = struct("channel", c, "mode", mode, "time", onset / fs, "scan", round(onset), "aligned", aligned, ...
                    "step", stepSI, "Rt", NaN, "Rs", NaN, "Rm", NaN, "Cm", q.Cm, "tau", q.tau, ...
                    "baseline", NaN, "fitOK", q.fitOK, "units", ch(pri).units, ...
                    "t", (0:cyc - 1)' / fs, "y", avg / siPerUnit(ch(pri).units), "nAveraged", obj.Pulses);
                if mode == "VC", r.Rt = q.Rt; r.Rs = q.Rs; r.Rm = q.Rm; r.baseline = q.Ihold;
                else, r.Rt = q.Rin; r.Rm = q.Rin; r.baseline = q.Vrest; end
                out = [out r]; %#ok<AGROW>
                k = find(arrayfun(@(x) x.channel == c, obj.Results), 1);
                if isempty(k), k = numel(obj.Results) + 1; end
                if isempty(obj.Results), obj.Results = r; else, obj.Results(k) = r; end
                obj.History(end+1) = struct("time", r.time, "channel", c, "mode", mode, "Rt", r.Rt, ...
                    "Rs", r.Rs, "Rm", r.Rm, "Cm", r.Cm, "baseline", r.baseline);
                d = rmfield(r, ["t", "y", "scan", "time", "units"]);
                acq.writeEvent(round(onset), "rccheck", sprintf("ch%d %s", c, mode), d);
            end
            if ~isempty(out) && ~isempty(obj.UpdateFcn)
                try, obj.UpdateFcn(obj); catch, end
            end
        end

        function release(obj)
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator)
                obj.Stimulator.wait(2); pause(0.1);
                delete(obj.Stimulator);
            end
            obj.Stimulator = []; obj.Cols.ao = strings(1, 0);
        end
    end
end

function [mode, sens] = ampState(a, w)
tg = [];
try, tg = a.telegraph(); catch, end
if isempty(tg), mode = a.getMode(); else, mode = tg.mode; end
sens = NaN;
if mode == "VC", sens = w.vcCmdSensitivity; elseif mode == "IC", sens = w.icCmdSensitivity; end
if ~isempty(tg) && tg.extCmdSensitivity > 0, sens = tg.extCmdSensitivity; end
end

function f = siPerUnit(u)
switch string(u)
    case "pA", f = 1e-12;
    case "nA", f = 1e-9;
    case "mV", f = 1e-3;
    case {"V", "A"}, f = 1;
    otherwise, f = 1;
end
end

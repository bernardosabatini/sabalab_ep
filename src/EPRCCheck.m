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
        Grabber = []                      % EPSweepGrabber: recent data, aligned bursts
        Cols = struct("ao", strings(1, 0), "chans", [])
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
            obj.Grabber = EPSweepGrabber(BufferSeconds=max(4, obj.Pulses * 3 * obj.PulseMs / 1000 + 2));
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
            if isempty(obj.Grabber), return; end
            obj.Grabber.addBlock(x, first, acq);
            if ~isempty(obj.Grabber.LastError), obj.LastError = obj.Grabber.LastError; end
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
            obj.Grabber.request(scan + 1 + nStep, nStep, cyc * obj.Pulses, chans, modes, steps, ...
                @(s, p, acq) obj.analyse(s, p, acq));
        end

        function analyse(obj, s, p, acq)
            % the grabber cut and aligned the burst: average the pulses and analyse
            fs = acq.Rate;
            nStep = round(obj.PulseMs / 1000 * fs);
            cyc = 3 * nStep;
            out = struct([]);
            for q = s
                c = q.channel; mode = q.mode; stepSI = q.step;
                segs = reshape(q.y(1 : cyc * obj.Pulses), cyc, obj.Pulses);   % row nStep + 1 is each pulse's edge
                avg = mean(segs, 2);
                a = analyzeTestPulse(avg, fs, nStep, nStep, stepSI, mode);
                yu = "pA"; f = 1e-12; if q.units == "V", yu = "mV"; f = 1e-3; end
                r = struct("channel", c, "mode", mode, "time", q.onset / fs, "scan", round(q.onset), "aligned", q.aligned, ...
                    "step", stepSI, "Rt", NaN, "Rs", NaN, "Rm", NaN, "Cm", a.Cm, "tau", a.tau, ...
                    "baseline", NaN, "fitOK", a.fitOK, "units", yu, ...
                    "t", (0:cyc - 1)' / fs, "y", avg / f, "nAveraged", obj.Pulses);
                if mode == "VC", r.Rt = a.Rt; r.Rs = a.Rs; r.Rm = a.Rm; r.baseline = a.Ihold;
                else, r.Rt = a.Rin; r.Rm = a.Rin; r.baseline = a.Vrest; end
                out = [out r]; %#ok<AGROW>
                k = find(arrayfun(@(x) x.channel == c, obj.Results), 1);
                if isempty(k), k = numel(obj.Results) + 1; end
                if isempty(obj.Results), obj.Results = r; else, obj.Results(k) = r; end
                obj.History(end+1) = struct("time", r.time, "channel", c, "mode", mode, "Rt", r.Rt, ...
                    "Rs", r.Rs, "Rm", r.Rm, "Cm", r.Cm, "baseline", r.baseline);
                d = rmfield(r, ["t", "y", "scan", "time", "units"]);
                acq.writeEvent(round(q.onset), "rccheck", sprintf("ch%d %s", c, mode), d);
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

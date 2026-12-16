classdef EPScope < handle
    %EPSCOPE Repeating test pulse on one or more amplifier channels, analysed live.
    %
    %   amps = openRigAmplifiers();
    %   s = EPScope(amps);                  % every channel; or EPScope(amps(2))
    %   s.UpdateFcn = @(s, r) disp([r.Rt]); % called for every block of pulses
    %   s.start();  ...  s.stop();
    %
    %   Each channel gets a square pulse on its command AO (wiring from
    %   rigConfig), and its primary output is recorded on the same hardware
    %   clock, so every response lines up exactly with its pulse. Responses are
    %   averaged over the last Averages pulses and analysed with
    %   analyzeTestPulse:
    %     VC: Rt (pipette resistance in the bath, then seal resistance), and in a
    %         cell Rs, Rm, Cm and the holding current;
    %     IC: input resistance, membrane tau and Cm, resting potential;
    %     I=0: no pulse; the trace is shown only.
    %   The pulse is added to the amplifier's own holding. Mode, gain and command
    %   sensitivity follow the amplifier as it changes (Commander telegraphs).
    %
    %   Needs the board's analog inputs to itself: stop any EPAcquisition first.
    %   Not saved to disk.

    properties
        PulseVCmV (1,1) double = 5          % voltage-clamp step, mV
        PulseICpA (1,1) double = -50        % current-clamp step, pA
        PulseMs (1,1) double {mustBePositive} = 10   % step length; the cycle is 3x this
        Rate (1,1) double {mustBePositive} = 50000
        Averages (1,1) double {mustBeInteger, mustBePositive} = 4
        UpdateFcn = []                      % f(scope, results) after each block
        TrendSeconds (1,1) double = 300     % history kept in Trend
        QueueSeconds (1,1) double = 1       % pulses queued ahead: size changes take this long to apply
    end

    properties (SetAccess = private)
        Amplifiers = MultiClamp700B.empty
        IsRunning (1,1) logical = false
        Results = struct([])                % latest analysis per channel (see results())
        Trend = struct("t", {}, "value", {}, "Rs", {}, "Cm", {}, "mode", {})  % per channel
        LastError = []
        Blocks (1,1) double = 0             % blocks analysed since start
    end

    properties (Access = private)
        Daq = []
        Ch = struct([])                      % per channel: wiring, mode, scales, average buffer
        nStep = 0
        CycleLen = 0
        CyclesPerBlock = 1
        Queue = zeros(0, 0, 2)               % per queued cycle and channel: [step (SI), mode code]
        StartTic = []
        QueueTarget = 0
    end

    properties (Constant)
        ModeCodes = ["VC", "IC", "I=0"]
    end

    methods
        function obj = EPScope(amps, opts)
            arguments
                amps = []
                opts.PulseVCmV (1,1) double = 5
                opts.PulseICpA (1,1) double = -50
                opts.PulseMs (1,1) double = 10
                opts.Averages (1,1) double = 4
            end
            if nargin < 1, amps = openRigAmplifiers(); end    % [] given = no channels
            obj.Amplifiers = amps;
            obj.PulseVCmV = opts.PulseVCmV; obj.PulseICpA = opts.PulseICpA;
            obj.PulseMs = opts.PulseMs; obj.Averages = opts.Averages;
        end

        function start(obj)
            if obj.IsRunning, return; end
            c = rigConfig();
            dev = findNIDevice(c.niSerial);
            n = numel(obj.Amplifiers);
            obj.nStep = round(obj.PulseMs / 1000 * obj.Rate);
            obj.CycleLen = 3 * obj.nStep;
            obj.CyclesPerBlock = max(1, ceil(0.1 * obj.Rate / obj.CycleLen));
            obj.Ch = struct([]);
            d = daq("ni"); d.Rate = obj.Rate;
            for k = 1:n
                a = obj.Amplifiers(k);
                wire = c.amp([c.amp.channel] == a.Channel);
                if isempty(wire) || isnan(wire.aiPrimary) || wire.aoCommand == ""
                    delete(d); error("EPScope:wiring", "rigConfig has no AO/AI wiring for channel %d.", a.Channel);
                end
                addoutput(d, dev, wire.aoCommand, "Voltage");
                ch = addinput(d, dev, wire.aiPrimary, "Voltage");
                tc = aiTerminalConfig(wire.aiPrimary, c);
                if tc ~= "", ch.TerminalConfig = tc; end
                s = struct("channel", a.Channel, "wire", wire, "mode", "VC", "scale", 1, ...
                    "units", "V", "si", 1, "sens", NaN, "tgCount", -1, ...
                    "buf", zeros(obj.CycleLen, 0), "bufKey", "");
                if isempty(obj.Ch), obj.Ch = s; else, obj.Ch(k) = s; end
                obj.readAmp(k);
            end
            obj.Daq = d;
            obj.Results = repmat(obj.emptyResult(), 1, n);
            for k = 1:n, obj.Results(k).channel = obj.Ch(k).channel; end
            obj.Trend = repmat(struct("t", [], "value", [], "Rs", [], "Cm", [], "mode", strings(0, 1)), 1, n);
            obj.Queue = zeros(0, n, 2);
            obj.Blocks = 0; obj.LastError = [];
            blockLen = obj.CycleLen * obj.CyclesPerBlock;
            % keep about QueueSeconds of pulses queued: the display can stall MATLAB for a
            % few hundred ms (first draw, window moves) and the output must not run dry
            nQ = max(3, ceil(obj.QueueSeconds / (blockLen / obj.Rate)));
            w = zeros(0, n);
            for j = 1:nQ, w = [w; obj.nextBlock()]; end %#ok<AGROW>
            preload(d, w);
            obj.QueueTarget = nQ * blockLen;
            d.ScansRequiredFcnCount = round(0.8 * obj.QueueTarget);
            d.ScansRequiredFcn = @(src, ~) obj.onRequired(src);
            d.ScansAvailableFcnCount = blockLen;
            d.ScansAvailableFcn = @(src, ~) obj.onAvailable(src);
            d.ErrorOccurredFcn = @(~, evt) obj.onError(evt);
            start(d, "continuous");
            obj.StartTic = tic;
            obj.IsRunning = true;
        end

        function stop(obj)
            if isempty(obj.Daq), obj.IsRunning = false; return; end
            d = obj.Daq; obj.Daq = [];
            obj.IsRunning = false;
            try, stop(d); catch, end
            d.ScansAvailableFcn = []; d.ScansRequiredFcn = []; d.ErrorOccurredFcn = [];
            try, write(d, zeros(1, numel(obj.Amplifiers))); catch, end   % command back to 0 V
            delete(d);
        end

        function delete(obj)
            obj.stop();
        end
    end

    methods (Access = private)
        function readAmp(obj, k)
            % Mode, primary scale and command sensitivity of channel k, read in full.
            a = obj.Amplifiers(k);
            s = obj.Ch(k);
            s.mode = a.getMode();
            sc = a.outputScale("Primary");
            s.scale = sc.scale; s.units = sc.units;
            s.si = siPerUnit(sc.units);
            tg = [];
            try, tg = a.telegraph(); s.tgCount = a.telegraphCount(); catch, end
            if s.mode == "VC", s.sens = s.wire.vcCmdSensitivity;
            elseif s.mode == "IC", s.sens = s.wire.icCmdSensitivity;
            else, s.sens = NaN;
            end
            if ~isempty(tg) && tg.mode == s.mode && tg.extCmdSensitivity > 0, s.sens = tg.extCmdSensitivity; end
            s.buf = zeros(obj.CycleLen, 0);         % new state: start the average again
            obj.Ch(k) = s;
        end

        function w = nextBlock(obj)
            % The next block of command output; remembers each cycle's step per channel.
            n = numel(obj.Ch);
            w = zeros(obj.CycleLen * obj.CyclesPerBlock, n);
            q = zeros(obj.CyclesPerBlock, n, 2);
            for k = 1:n
                s = obj.Ch(k);
                code = find(obj.ModeCodes == s.mode, 1);
                switch s.mode
                    case "VC", stepSI = obj.PulseVCmV * 1e-3;
                    case "IC", stepSI = obj.PulseICpA * 1e-12;
                    otherwise, stepSI = 0;
                end
                ao = stepSI / s.sens;
                if ~isfinite(ao), ao = 0; stepSI = 0; end
                ao = max(-10, min(10, ao));
                stepSI = ao * s.sens * (stepSI ~= 0);
                cyc = zeros(obj.CycleLen, 1);
                cyc(obj.nStep + 1 : 2 * obj.nStep) = ao;
                w(:, k) = repmat(cyc, obj.CyclesPerBlock, 1);
                q(:, k, 1) = stepSI; q(:, k, 2) = code;
            end
            obj.Queue = cat(1, obj.Queue, q);
        end

        function onRequired(obj, src)
            if ~obj.IsRunning, return; end
            try
                while obj.IsRunning && src.NumScansQueued < obj.QueueTarget
                    write(src, obj.nextBlock());
                end
            catch e
                obj.LastError = e;
            end
        end

        function onAvailable(obj, src)
            blockLen = obj.CycleLen * obj.CyclesPerBlock;
            while obj.IsRunning && src.NumScansAvailable >= blockLen
                x = read(src, blockLen, "OutputFormat", "Matrix");
                q = obj.Queue(1:obj.CyclesPerBlock, :, :);
                obj.Queue(1:obj.CyclesPerBlock, :, :) = [];
                try
                    obj.analyse(x, q);
                catch e
                    obj.LastError = e;
                    warning("EPScope:analyse", "%s", e.message);
                end
            end
        end

        function analyse(obj, x, q)
            obj.Blocks = obj.Blocks + 1;
            t = toc(obj.StartTic);
            for k = 1:numel(obj.Ch)
                a = obj.Amplifiers(k);
                % Commander telegraphs mode/gain changes: re-read before trusting the scale
                cnt = -1;
                try, cnt = a.telegraphCount(); catch, end
                if cnt ~= obj.Ch(k).tgCount, obj.readAmp(k); end
                s = obj.Ch(k);
                code = find(obj.ModeCodes == s.mode, 1);
                % keep only cycles delivered in the current mode
                y = reshape(x(:, k), obj.CycleLen, []) * s.scale * s.si;   % SI
                ok = q(:, k, 2) == code;
                stepSI = q(find(ok, 1, "last"), k, 1);
                if isempty(stepSI), continue; end
                key = sprintf("%s %g %g", s.mode, stepSI, s.scale);
                if key ~= s.bufKey, s.buf = zeros(obj.CycleLen, 0); s.bufKey = key; end
                s.buf = [s.buf y(:, ok & q(:, k, 1) == stepSI)];
                if size(s.buf, 2) > obj.Averages, s.buf = s.buf(:, end - obj.Averages + 1:end); end
                obj.Ch(k) = s;
                avg = mean(s.buf, 2);
                r = obj.emptyResult();
                r.channel = s.channel; r.mode = s.mode; r.units = s.units; r.step = stepSI;
                r.nAveraged = size(s.buf, 2); r.time = t;
                r.t = (0:obj.CycleLen - 1)' / obj.Rate;
                r.y = avg / s.si;                                         % display units
                if stepSI ~= 0
                    p = analyzeTestPulse(avg, obj.Rate, obj.nStep, obj.nStep, stepSI, s.mode);
                    r.fitOK = p.fitOK; r.fitT = p.fitT; r.fitY = p.fitY / s.si;
                    r.tau = p.tau; r.Cm = p.Cm;
                    if s.mode == "VC"
                        r.Rt = p.Rt; r.Rs = p.Rs; r.Rm = p.Rm; r.baseline = p.Ihold;
                    else
                        r.Rt = p.Rin; r.Rm = p.Rin; r.baseline = p.Vrest;
                    end
                else
                    r.baseline = mean(avg);
                end
                obj.Results(k) = r;
                tr = obj.Trend(k);
                tr.t(end+1, 1) = t; tr.value(end+1, 1) = r.Rt;
                tr.Rs(end+1, 1) = r.Rs; tr.Cm(end+1, 1) = r.Cm; tr.mode(end+1, 1) = s.mode;
                old = tr.t < t - obj.TrendSeconds;
                if any(old)
                    tr.t(old) = []; tr.value(old) = []; tr.Rs(old) = []; tr.Cm(old) = []; tr.mode(old) = [];
                end
                obj.Trend(k) = tr;
            end
            if ~isempty(obj.UpdateFcn)
                try
                    obj.UpdateFcn(obj, obj.Results);
                catch e
                    warning("EPScope:update", "UpdateFcn: %s", e.message);
                end
            end
        end

        function onError(obj, evt)
            obj.LastError = evt.Error;
            obj.IsRunning = false;               % the hardware has stopped
            warning("EPScope:daq", "DAQ error: %s", evt.Error.message);
        end
    end

    methods (Static, Access = private)
        function r = emptyResult()
            % Rt: VC total resistance (Ω), IC input resistance (Ω). Rs, Rm (Ω), Cm (F),
            % tau (s), baseline: holding current (A, VC) or resting potential (V, IC).
            % t, y: averaged trace (s, display units); fitT, fitY: the transient fit.
            r = struct("channel", 0, "mode", "", "units", "", "step", 0, "nAveraged", 0, ...
                "time", 0, "Rt", NaN, "Rs", NaN, "Rm", NaN, "Cm", NaN, "tau", NaN, ...
                "baseline", NaN, "fitOK", false, "t", [], "y", [], "fitT", [], "fitY", []);
        end
    end
end

function f = siPerUnit(u)
switch u
    case "pA", f = 1e-12;
    case "nA", f = 1e-9;
    case "mV", f = 1e-3;
    otherwise, f = 1;
end
end

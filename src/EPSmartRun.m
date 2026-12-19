classdef EPSmartRun < handle
    %EPSMARTRUN Base class for smart buttons: experiments that adapt to the cell.
    %
    %   A smart run plays one sweep at a time on one amplifier channel while
    %   the recording runs. After each sweep's data arrive (cut out and aligned
    %   by EPSweepGrabber) it analyses them, then decides the next sweep:
    %
    %     begin()  ->  loop { [stim, reason] = decide();  stop if stim is empty
    %                         play(stim);  analyseSweep(sweep) }  ->  summarize()
    %
    %   Subclasses (EPSmartIV) supply begin, decide, analyseSweep, summarize
    %   and progress. This class plays the sweeps, checks the amplifier mode
    %   before each one, logs events of type "smart <Kind>" (start, each
    %   sweep at its aligned onset, end with the summary) and writes the
    %   summary to <recording>_<Kind><N>.json next to the data.
    %
    %   run.start(); ... run.stop() (after the current sweep) or run.abort().
    %   Feed it data: EPAcquisition.DataAvailableFcn -> run.addBlock(x, first, acq).
    %   UpdateFcn(run) is called after each sweep and when the state changes.

    properties
        Acquisition = []                  % EPAcquisition (recording)
        Amplifiers = MultiClamp700B.empty
        Channel (1,1) double = 1          % MultiClamp channel
        Config = []                       % rigConfig(); [] = read at start
        UpdateFcn = []                    % f(run)
        SaveResults (1,1) logical = true  % write the JSON summary at the end
    end

    properties (SetAccess = protected)
        Kind (1,1) string = "smart"       % short name: events "smart <Kind>", files _<Kind>N.json
        RequiredMode (1,1) string = ""    % "VC" / "IC" / "" (either)
        State (1,1) string = "idle"       % idle | running | stopping
        Phase (1,1) string = ""
        Message (1,1) string = ""         % one line of progress
        Summary = struct()
        StopReason (1,1) string = ""
        LastError = []
        SavedFile (1,1) string = ""
        Mode (1,1) string = ""            % amplifier mode at start
        Sens (1,1) double = NaN           % command sensitivity (A/V in IC, V/V in VC)
        SweepCount (1,1) double = 0       % sweeps played
    end

    properties (Access = protected)
        Grabber = []
        Stimulator = []
        Timer = []
        T0 = []
        NextPlay (1,1) double = 0
        Waiting (1,1) logical = false
        PlayTime (1,1) double = 0
        WaitLimit (1,1) double = 5
        Fail (1,1) string = ""            % set when something goes wrong in a callback: the run ends
    end

    methods
        function start(obj)
            if obj.State ~= "idle", error("EPSmartRun:running", "Already running."); end
            a = obj.Acquisition;
            if isempty(a) || ~a.IsRunning
                error("EPSmartRun:recording", "Start recording first: the sweeps are analysed from the recording.");
            end
            c = obj.Config; if isempty(c), c = rigConfig(); obj.Config = c; end
            w = c.amp([c.amp.channel] == obj.Channel);
            if isempty(w) || w.aoCommand == ""
                error("EPSmartRun:wiring", "Channel %d has no command output in the settings.", obj.Channel);
            end
            st = obj.ampState();
            if obj.RequiredMode ~= "" && st.mode ~= obj.RequiredMode
                error("EPSmartRun:mode", "Channel %d is in %s; this needs %s. Switch the amplifier first.", ...
                    obj.Channel, modeName(st.mode), modeName(obj.RequiredMode));
            end
            if ~isfinite(st.sens) || st.sens <= 0
                error("EPSmartRun:sensitivity", "No command sensitivity for channel %d.", obj.Channel);
            end
            obj.Mode = st.mode; obj.Sens = st.sens;
            obj.LastError = []; obj.Fail = ""; obj.StopReason = ""; obj.SavedFile = ""; obj.Summary = struct();
            obj.SweepCount = 0; obj.Waiting = false; obj.NextPlay = 0;
            obj.Grabber = EPSweepGrabber(BufferSeconds=8);
            obj.begin();
            obj.Stimulator = EPStimulator(Acquisition=a, AOChannels=w.aoCommand, Verbose=false);
            obj.Stimulator.prepare();
            obj.State = "running";
            obj.T0 = tic;
            a.logEvent("smart " + obj.Kind, sprintf("ch%d start", obj.Channel), obj.startDetails());
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.05, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.tick(), ErrorFcn=@(~, e) obj.timerError(e), Name="EPSmartRun");
            start(obj.Timer);
            obj.notify_();
        end

        function stop(obj)
            %STOP End after the current sweep.
            if obj.State == "running", obj.State = "stopping"; obj.notify_(); end
        end

        function abort(obj)
            %ABORT End now.
            if obj.State ~= "idle", obj.finish("aborted"); end
        end

        function tf = isRunning(obj)
            tf = obj.State ~= "idle";
        end

        function addBlock(obj, x, first, acq)
            g = obj.Grabber;                  % the run can finish (and drop it) while this runs
            if isempty(g) || obj.State == "idle", return; end
            g.addBlock(x, first, acq);
            if ~isempty(g.LastError) && obj.Fail == "" && obj.State ~= "idle"
                obj.Fail = "data: " + g.LastError.message;
            end
        end

        function s = progress(obj)
            s = obj.Message;
        end

        function delete(obj)
            obj.killTimer();
            obj.release();
        end

        function summary = simulate(obj, cellFcn, opts)
            %SIMULATE Run the decisions offline against a model: no hardware, no recording.
            %   cellFcn(stim, fs) returns the grabber struct for one sweep (y in SI,
            %   nPre + n rows, the edge between rows nPre and nPre + 1).
            arguments
                obj
                cellFcn
                opts.Rate (1,1) double = 10000
                opts.Mode (1,1) string = "IC"
                opts.MaxSweeps (1,1) double = 100
            end
            obj.Mode = opts.Mode; obj.Sens = 1;
            obj.LastError = []; obj.Fail = ""; obj.StopReason = ""; obj.Summary = struct(); obj.SweepCount = 0;
            obj.begin();
            obj.State = "running";
            how = "max sweeps";
            for k = 1:opts.MaxSweeps
                [stim, reason] = obj.decide();
                if isempty(stim), how = reason; break; end
                obj.SweepCount = obj.SweepCount + 1;
                s = cellFcn(stim, opts.Rate);
                obj.analyseSweep(s, stim.info);
                if obj.Fail ~= "", how = "error: " + obj.Fail; break; end
            end
            obj.StopReason = how;
            obj.Summary = obj.summarize();
            obj.Summary.stopReason = how;
            obj.State = "idle";
            summary = obj.Summary;
        end
    end

    %% for subclasses
    methods (Access = protected)
        function begin(obj) %#ok<MANU>
            % reset the subclass's own state
        end

        function [stim, reason] = decide(obj) %#ok<MANU>
            % stim: struct(I (column, command in SI: A in IC, V in VC; row 1
            % and the last row stay at 0), nPre (samples before the edge: the
            % edge is row nPre + 2), n (samples to grab from the edge), edge
            % (step at the edge, SI, for alignment; 0 = none), interval (s
            % from this sweep's start to the next), label, info (struct)).
            % Empty stim = done, for the reason given.
            stim = []; reason = "done";
        end

        function d = analyseSweep(obj, s, info) %#ok<INUSD>
            % s: the grabber's struct for this channel. Return the event's details.
            d = struct();
        end

        function s = summarize(obj) %#ok<MANU>
            s = struct();
        end

        function d = startDetails(obj)
            d = struct("channel", obj.Channel, "mode", obj.Mode);
        end

        function st = ampState(obj)
            a = obj.Amplifiers([obj.Amplifiers.Channel] == obj.Channel);
            if isempty(a), error("EPSmartRun:amp", "MultiClamp channel %d is not open.", obj.Channel); end
            c = obj.Config; if isempty(c), c = rigConfig(); end
            w = c.amp([c.amp.channel] == obj.Channel);
            tg = [];
            try, tg = a(1).telegraph(); catch, end
            if isempty(tg), mode = a(1).getMode(); else, mode = tg.mode; end
            sens = NaN;
            if mode == "VC" && ~isempty(w), sens = w.vcCmdSensitivity; end
            if mode == "IC" && ~isempty(w), sens = w.icCmdSensitivity; end
            if ~isempty(tg) && tg.extCmdSensitivity > 0, sens = tg.extCmdSensitivity; end
            st = struct("mode", string(mode), "sens", sens);
        end

        function setMessage(obj, msg)
            obj.Message = msg;
        end
    end

    methods (Access = private)
        function tick(obj)
            if ~isvalid(obj) || obj.State == "idle", return; end
            a = obj.Acquisition;
            if ~a.IsRunning, obj.finish("recording stopped"); return; end
            if obj.Fail ~= "", obj.finish("error: " + obj.Fail); return; end
            if obj.Waiting
                if toc(obj.T0) - obj.PlayTime > obj.WaitLimit
                    obj.finish("error: no data for the sweep (is the channel's primary output recorded?)");
                end
                return
            end
            if obj.State == "stopping", obj.finish("stopped"); return; end
            if toc(obj.T0) < obj.NextPlay || obj.Stimulator.isBusy(), return; end
            try
                [stim, reason] = obj.decide();
                if isempty(stim), obj.finish(reason); return; end
                obj.play(stim);
            catch e
                obj.LastError = e;
                obj.finish("error: " + e.message);
                return
            end
            obj.notify_();
        end

        function play(obj, st)
            now = obj.ampState();
            if now.mode ~= obj.Mode
                error("EPSmartRun:mode", "The amplifier changed to %s during the run.", modeName(now.mode));
            end
            obj.Sens = now.sens;
            V = st.I(:) / obj.Sens;
            if any(abs(V) > 10), error("EPSmartRun:range", "The command would exceed ±10 V."); end
            a = obj.Acquisition;
            fs = a.Rate;
            obj.Stimulator.play(V, sprintf("smart %s ch%d", obj.Kind, obj.Channel), st.info);
            scan = a.currentScanEstimate();
            obj.SweepCount = obj.SweepCount + 1;
            obj.PlayTime = toc(obj.T0);
            obj.NextPlay = obj.PlayTime + st.interval;
            obj.WaitLimit = numel(V) / fs + obj.Grabber.SearchAfter + 3;
            obj.Waiting = true;
            obj.Grabber.request(scan + 1 + st.nPre, st.nPre, st.n, obj.Channel, obj.Mode, st.edge, ...
                @(s, p, acq) obj.gotSweep(s, p, acq), st.info);
        end

        function gotSweep(obj, s, p, acq)
            % runs in the acquisition's data callback
            obj.Waiting = false;
            if obj.State == "idle", return; end
            if isempty(s)
                obj.Fail = sprintf("channel %d's primary output is not recorded", obj.Channel); return
            end
            try
                d = obj.analyseSweep(s(1), p.info);
                if ~isempty(d)
                    d.aligned = s(1).aligned;
                    acq.writeEvent(round(s(1).onset), "smart " + obj.Kind, ...
                        sprintf("ch%d sweep %d", obj.Channel, obj.SweepCount), d);
                end
            catch e
                obj.LastError = e;
                obj.Fail = "analysis: " + e.message;
                return
            end
            obj.notify_();
        end

        function finish(obj, how)
            obj.killTimer();
            obj.release();
            obj.StopReason = how;
            try
                obj.Summary = obj.summarize();
            catch e
                obj.LastError = e; obj.Summary = struct("error", string(e.message));
            end
            obj.Summary.stopReason = how;
            a = obj.Acquisition;
            try, a.logEvent("smart " + obj.Kind, sprintf("ch%d end", obj.Channel), obj.Summary); catch, end
            if obj.SaveResults
                try, obj.save(); catch e, obj.LastError = e; end
            end
            obj.State = "idle";
            obj.Grabber = [];
            obj.notify_();
        end

        function save(obj)
            a = obj.Acquisition;
            f = string(a.CurrentFile);
            if f == "", return; end
            [d, n] = fileparts(f);
            k = 1;
            while isfile(fullfile(d, sprintf("%s_%s%d.json", n, obj.Kind, k))), k = k + 1; end
            obj.SavedFile = fullfile(d, sprintf("%s_%s%d.json", n, obj.Kind, k));
            fid = fopen(obj.SavedFile, "w");
            if fid < 0, error("EPSmartRun:save", "Cannot write %s", obj.SavedFile); end
            fprintf(fid, "%s", jsonencode(obj.Summary, PrettyPrint=true));
            fclose(fid);
        end

        function release(obj)
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator)
                try, obj.Stimulator.wait(5); pause(0.2); catch, end
                delete(obj.Stimulator);
            end
            obj.Stimulator = [];
        end

        function killTimer(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer)
                stop(obj.Timer); delete(obj.Timer);
            end
            obj.Timer = [];
        end

        function timerError(obj, e)
            obj.LastError = MException("EPSmartRun:timer", "%s", e.Data.message);
            obj.finish("error: " + e.Data.message);
        end

        function notify_(obj)
            if ~isempty(obj.UpdateFcn)
                try, obj.UpdateFcn(obj); catch, end
            end
        end
    end
end

function s = modeName(m)
switch string(m)
    case "VC", s = "voltage clamp";
    case "IC", s = "current clamp";
    case "I=0", s = "I = 0";
    otherwise, s = string(m);
end
end

classdef EPAgentRig < handle
    %EPAGENTRIG The experiment agent's tools on the real rig (EPRig, its recording and amplifier).
    %
    %   b = EPAgentRig(rig, 2);        % channel 2; EPRig forwards data blocks to b.addBlock
    %   ag = EPAgent(Client=EPClaudeClient(), Backend=b);
    %
    %   Each tool starts and returns at once; a timer checks for the end and
    %   calls the agent back with a short result (agentResults):
    %     rc_check            a one-off EPRCCheck burst on the channel (the
    %                         periodic RC check pauses meanwhile)
    %     set_mode            MultiClamp mode, read back after 1.5 s
    %     set_holding         holding (mV in VC, pA in IC) and enable, then
    %                         the primary output's mean after 2 s
    %     run_smart_iv        EPRig.runSmartIV, its summary and PNG
    %     record_spontaneous  EPSpontRecorder (the RC check pauses)
    %     run_protocol        EPRig.runProtocol, after checking its amplitudes
    %     wait, add_note
    %   snapshot / restore put back the mode and every holding the agent
    %   changed. Events are logged in the recording as type "agent".

    properties
        Channel (1,1) double = 1
        HealthChecks (1,1) logical = true  % passed to the smart IV
    end

    properties (SetAccess = private)
        Rig = []
        Busy (1,1) logical = false
    end

    properties (Access = private)
        Amp = []
        Timer = []
        Kind (1,1) string = ""
        Fcn = []
        Input = []
        Until (1,1) double = 0
        T0 = []
        RCc = []
        Spont = []
        Suspended (1,1) logical = false
        Recent = []                         % the channel's primary output, last 2 s, in its units
        RecentUnits (1,1) string = ""
        Orig = struct()                     % holding (SI) and enable per mode, before the agent changed them
    end

    methods
        function obj = EPAgentRig(rig, channel)
            obj.Rig = rig; obj.Channel = channel;
            a = rig.Amplifiers([rig.Amplifiers.Channel] == channel);
            if isempty(a), error("EPAgentRig:amp", "MultiClamp channel %d is not open.", channel); end
            obj.Amp = a(1);
            obj.T0 = tic;
        end

        function s = state(obj)
            [mode, hold, units, on] = obj.ampNow();
            s = struct("channel", obj.Channel, "mode", mode, "holding", hold, "holdingUnits", units, ...
                "holdingEnabled", on, "primaryMean", obj.primaryMean(), "primaryUnits", obj.RecentUnits);
            a = obj.Rig.Acq;
            s.recording = a.IsRunning;
            s.recordingSeconds = a.ScansAcquired / a.Rate;
            s.file = string(a.CurrentFile);
            s.lastRC = obj.rcResult(Inf);
            s.protocols = obj.Rig.Library.names("protocols");
        end

        function start(obj, name, in, fcn)
            if obj.Busy, error("EPAgentRig:busy", "A tool is already running."); end
            obj.Kind = name; obj.Input = in; obj.Fcn = fcn; obj.Busy = true;
            obj.Until = toc(obj.T0);
            try
                switch name
                    case "rc_check"
                        obj.suspendRC(true);
                        u = obj.Rig.controls();
                        obj.RCc = EPRCCheck(Acquisition=obj.Rig.Acq, Amplifiers=obj.Rig.Amplifiers, Channels=obj.Channel, ...
                            Period=3600, Pulses=in.pulses, PulseMs=in.pulse_ms, PulseVCmV=u.vcStep.Value, ...
                            PulseICpA=u.icStep.Value);
                        obj.RCc.start();
                        obj.Until = toc(obj.T0) + 6 + in.pulses * 3 * in.pulse_ms / 1000;   % time out after
                    case "set_mode"
                        obj.Amp.setMode(string(in.mode));
                        obj.Until = toc(obj.T0) + 2.5;       % the recording follows the telegraph within ~1 s
                    case "set_holding"
                        [mode, ~, ~, ~] = obj.ampNow();
                        if ~isfield(obj.Orig, mode)
                            obj.Orig.(mode) = [obj.Amp.getHolding(), obj.Amp.getHoldingEnable()];
                        end
                        f = 1e-3; if mode == "IC", f = 1e-12; end
                        obj.Amp.setHolding(in.value * f);
                        obj.Amp.setHoldingEnable(logical(in.enable));
                        obj.Until = toc(obj.T0) + 2;
                    case "run_smart_iv"
                        obj.Rig.runSmartIV(obj.Channel, in.step_mv, StepMs=in.step_ms, Interval=in.interval_s, ...
                            MaxPA=in.max_pa, CheckHealth=obj.HealthChecks);
                    case "record_spontaneous"
                        [mode, hold] = obj.ampNow();
                        obj.suspendRC(true);
                        obj.Spont = EPSpontRecorder(Acquisition=obj.Rig.Acq, Channel=obj.Channel, Seconds=in.seconds, ...
                            Direction=string(in.direction), Mode=mode, Holding=hold);
                        obj.Spont.start();
                        obj.Until = toc(obj.T0) + in.seconds + 30;
                    case "run_protocol"
                        err = obj.checkProtocol(string(in.name));
                        if err ~= "", obj.deliverLater(struct("error", err)); return; end
                        obj.Rig.runProtocol(string(in.name));
                    case "wait"
                        obj.Until = toc(obj.T0) + in.seconds;
                    case "add_note"
                        obj.Rig.addNote(string(in.text));
                        obj.deliverLater(struct("ok", true, "summary", "Note: " + string(in.text))); return
                    otherwise
                        error("EPAgentRig:tool", "Unknown tool %s.", name);
                end
            catch e
                obj.cleanupTool();
                obj.Busy = false; obj.Fcn = [];
                rethrow(e);
            end
            obj.startTimer();
        end

        function tf = busy(obj)
            tf = obj.Busy;
        end

        function cancel(obj)
            obj.killTimer();
            if obj.Busy
                try
                    switch obj.Kind
                        case "run_smart_iv", if obj.Rig.smartRunning(), obj.Rig.Smart.abort(); end
                        case "run_protocol"
                            r = obj.Rig.Runner;
                            if ~isempty(r) && isvalid(r) && r.isRunning(), r.abort(); end
                    end
                catch
                end
            end
            obj.cleanupTool();
            obj.Busy = false; obj.Fcn = [];
        end

        function s = snapshot(obj)
            [mode, ~, ~, ~] = obj.ampNow();
            s = struct("mode", mode);
            obj.Orig = struct();
        end

        function msg = restore(obj, s)
            % put back each holding the agent changed, then the starting mode
            msg = "";
            if isempty(s), return; end
            done = strings(0, 1);
            for m = string(fieldnames(obj.Orig))'
                [now, ~, ~, ~] = obj.ampNow();
                if now ~= m, obj.Amp.setMode(m); pause(0.5); end
                v = obj.Orig.(m);
                obj.Amp.setHolding(v(1)); obj.Amp.setHoldingEnable(logical(v(2)));
                f = 1e3; u = "mV"; if m == "IC", f = 1e12; u = "pA"; end
                done(end+1) = sprintf("%s holding %.1f %s (%s)", m, v(1) * f, u, ifelse(v(2), "on", "off")); %#ok<AGROW>
            end
            [now, ~, ~, ~] = obj.ampNow();
            if now ~= s.mode, obj.Amp.setMode(s.mode); pause(0.5); done(end+1) = "mode " + s.mode; end
            obj.Orig = struct();
            if ~isempty(done), msg = "Restored " + strjoin(done, ", ") + "."; end
        end

        function h = health(obj)
            h = obj.rcResult(60);
        end

        function logEvent(obj, label, details)
            a = obj.Rig.Acq;
            if ~a.IsRunning, return; end
            if ~isstruct(details), details = struct("value", details); end
            try, a.logEvent("agent", "ch" + obj.Channel + " " + string(label), details); catch, end
        end

        function b = outBase(obj)
            b = "";
            f = string(obj.Rig.Acq.CurrentFile);
            if f == "", return; end
            [d, n] = fileparts(f);
            b = fullfile(d, n + "_agent");
        end

        function tf = isAlive(obj)
            tf = obj.Rig.Acq.IsRunning;
        end

        function addBlock(obj, x, first, acq)
            % from EPRig's data callback: the recent primary, and the tools that read the data
            ch = acq.ChannelHistory(end).channels;
            if iscell(ch), ch = [ch{:}]; end
            pri = find([ch.amplifierChannel] == obj.Channel & startsWith([ch.signal], "primary"), 1);
            if ~isempty(pri)
                if string(ch(pri).units) ~= obj.RecentUnits, obj.Recent = []; end   % the mode changed
                obj.RecentUnits = string(ch(pri).units);
                obj.Recent = [obj.Recent; double(x(:, pri)) * ch(pri).scale];
                keep = round(2 * acq.Rate);
                if numel(obj.Recent) > keep, obj.Recent = obj.Recent(end - keep + 1:end); end
            end
            if ~isempty(obj.RCc) && isvalid(obj.RCc), obj.RCc.addBlock(x, first, acq); end
            if ~isempty(obj.Spont) && isvalid(obj.Spont), obj.Spont.addBlock(x, first, acq); end
        end

        function delete(obj)
            if ~isempty(obj.Rig) && isvalid(obj.Rig), obj.cancel(); else, obj.killTimer(); end
        end
    end

    methods (Access = private)
        function poll(obj)
            if ~isvalid(obj) || ~obj.Busy, return; end
            t = toc(obj.T0);
            res = []; files = strings(0, 1);
            switch obj.Kind
                case "rc_check"
                    r = obj.RCc.Results;
                    if ~isempty(r)
                        r = rcUnits(r([r.channel] == obj.Channel));
                        [~, hold] = obj.ampNow();
                        r.holding = hold; r.pulses = obj.Input.pulses; r.pulseMs = obj.Input.pulse_ms;
                        res = agentResults("rc", r);
                    elseif t > obj.Until
                        msg = "no result (is the channel's primary output recorded?)";
                        if ~isempty(obj.RCc.LastError), msg = obj.RCc.LastError.message; end
                        res = struct("error", "RC check: " + msg);
                    end
                case {"set_mode", "set_holding", "wait"}
                    if t >= obj.Until
                        res = obj.state(); res = rmfield(res, ["lastRC", "protocols", "file"]);
                        res.summary = sprintf("%s, holding %g %s (%s); primary %.1f %s", res.mode, res.holding, ...
                            res.holdingUnits, ifelse(res.holdingEnabled, "on", "off"), res.primaryMean, res.primaryUnits);
                        if obj.Kind == "wait", res.summary = sprintf("Waited %g s. ", obj.Input.seconds) + res.summary; end
                    end
                case "run_smart_iv"
                    if ~obj.Rig.smartRunning()
                        s = obj.Rig.Smart.Summary;
                        if startsWith(string(s.stopReason), ["error", "aborted", "recording"]) || ~isfield(s, "cell") ...
                                || isempty(fieldnames(s.cell))
                            res = struct("error", "The IV stopped: " + string(s.stopReason));
                        else
                            res = agentResults("iv", s);
                        end
                        f = string(obj.Rig.Smart.SavedFile);
                        if f ~= ""
                            [d, n] = fileparts(f); p = fullfile(d, n + ".png");
                            files = f; if isfile(p), files = [p; f]; end
                        end
                    end
                case "record_spontaneous"
                    sp = obj.Spont;
                    if sp.State == "done"
                        res = agentResults("spont", sp.Summary); files = sp.Files;
                    elseif sp.State == "failed"
                        res = struct("error", "Spontaneous recording: " + sp.Message);
                    elseif t > obj.Until
                        res = struct("error", "Spontaneous recording: no data arrived.");
                    end
                case "run_protocol"
                    r = obj.Rig.Runner;
                    if isempty(r) || ~isvalid(r) || ~r.isRunning()
                        if ~isempty(r) && ~isempty(r.LastError)
                            res = struct("error", "Protocol stopped: " + r.LastError.message);
                        else
                            res = struct("protocol", r.Protocol, "sweeps", r.Played, "planned", numel(r.Plan), ...
                                "summary", sprintf("Protocol %s: %d of %d sweeps played", r.Protocol, r.Played, numel(r.Plan)));
                        end
                    end
            end
            if isempty(res), return; end
            obj.finishTool(res, files);
        end

        function finishTool(obj, res, files)
            obj.killTimer();
            obj.cleanupTool();
            fcn = obj.Fcn; obj.Fcn = []; obj.Busy = false;
            if ~isempty(fcn), fcn(res, files); end
        end

        function deliverLater(obj, res)
            obj.Timer = timer(StartDelay=0.05, TimerFcn=@(~, ~) obj.finishTool(res, strings(0, 1)), Name="EPAgentRig");
            start(obj.Timer);
        end

        function cleanupTool(obj)
            if ~isempty(obj.RCc) && isvalid(obj.RCc), delete(obj.RCc); end
            obj.RCc = [];
            if ~isempty(obj.Spont) && isvalid(obj.Spont), obj.Spont.abort(); end
            obj.Spont = [];
            obj.suspendRC(false);
        end

        function suspendRC(obj, tf)
            rc = obj.Rig.RC;
            if tf
                if ~isempty(rc) && isvalid(rc) && ~rc.Suspended, rc.suspend(true); obj.Suspended = true; end
            elseif obj.Suspended
                if ~isempty(rc) && isvalid(rc) && ~obj.Rig.smartRunning(), rc.suspend(false); end
                obj.Suspended = false;
            end
        end

        function [mode, hold, units, on] = ampNow(obj)
            tg = [];
            try, tg = obj.Amp.telegraph(); catch, end
            if isempty(tg), mode = string(obj.Amp.getMode()); else, mode = string(tg.mode); end
            v = obj.Amp.getHolding(); on = logical(obj.Amp.getHoldingEnable());
            if mode == "IC", hold = round(v * 1e12, 1); units = "pA";
            else, hold = round(v * 1e3, 2); units = "mV"; end
        end

        function m = primaryMean(obj)
            m = NaN;
            n = numel(obj.Recent);
            if n, m = mean(obj.Recent(max(1, n - round(n / 4) + 1):end)); end   % the last 0.5 s
        end

        function r = rcResult(obj, maxAge)
            % the periodic RC check's latest result for the channel, if recent
            r = [];
            rc = obj.Rig.RC;
            if isempty(rc) || ~isvalid(rc) || isempty(rc.Results), return; end
            x = rc.Results([rc.Results.channel] == obj.Channel);
            if isempty(x), return; end
            a = obj.Rig.Acq;
            age = a.currentScanEstimate() / a.Rate - x.time;
            if age > maxAge, return; end
            x = rcUnits(x);
            r = struct("mode", x.mode, "Rt", x.Rt, "Rs", x.Rs, "Rm", x.Rm, "Cm", x.Cm, "ageSeconds", round(age));
            if x.mode == "VC", r.Ihold = x.baseline; else, r.Vrest = x.baseline; end
            [~, r.holding] = obj.ampNow();
        end

        function err = checkProtocol(obj, name)
            % every sweep's amplifier patterns within +-1500 pA / +-150 mV
            err = "";
            lib = obj.Rig.Library;
            if ~ismember(name, lib.names("protocols")), err = "No protocol named " + name + "."; return; end
            plan = lib.plan(name);
            fs = obj.Rig.Acq.Rate;
            for e = plan
                [Y, outs] = lib.sweepValues(e.sweep, fs, e.patch);
                for k = 1:numel(outs)
                    lim = Inf;
                    if outs(k).units == "pA", lim = 1500; elseif outs(k).units == "mV", lim = 150; end
                    if max(abs(Y(:, k))) > lim
                        err = sprintf("Protocol %s goes to %g %s on %s, beyond the rig's limit of %g %s.", ...
                            name, max(abs(Y(:, k))), outs(k).units, outs(k).output, lim, outs(k).units);
                        return
                    end
                end
            end
        end

        function startTimer(obj)
            obj.killTimer();
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.1, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.poll(), Name="EPAgentRig");
            start(obj.Timer);
        end

        function killTimer(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = [];
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function r = rcUnits(r)
% EPRCCheck results are SI: to MOhm, pF, ms, and pA (VC) or mV (IC)
r.Rs = r.Rs / 1e6; r.Rm = r.Rm / 1e6; r.Rt = r.Rt / 1e6;
r.Cm = r.Cm * 1e12; r.tau = r.tau * 1e3;
if r.mode == "VC", r.baseline = r.baseline * 1e12; else, r.baseline = r.baseline * 1e3; end
end

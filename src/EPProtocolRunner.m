classdef EPProtocolRunner < handle
    %EPPROTOCOLRUNNER Play a protocol (EPLibrary) during a recording, sweep by sweep.
    %
    %   r = EPProtocolRunner(Library=lib, Acquisition=acq, Amplifiers=amps);
    %   r.run("IV -100 to +50 pA");     % returns at once; a timer plays the sweeps
    %   r.pause(); r.resume(); r.stop();  % stop: after the sweep that is playing
    %   r.abort();                        % stop now, outputs back to idle
    %   r.progress()                      % "step 1, sweep 4 of 7, next in 3.2 s"
    %
    %   A protocol runs only while Acquisition is recording; every sweep is
    %   logged there as a "stim" event (protocol, step, repeat, the changed
    %   value, and per output its pattern, the amplifier mode and command
    %   sensitivity used, and the peak volts), with "protocol" events at the
    %   start and end. For sample-exact onsets set the rig's marker line
    %   (Settings) and record it as a digital input.
    %
    %   Amplifier commands: patterns in mV play only in voltage clamp and
    %   patterns in pA only in current clamp; the mode and the external
    %   command sensitivity come from Commander's telegraph (else SDK mode and
    %   the settings' sensitivity) at the moment each sweep is played.
    %   Other analog outputs: volts = value / scale. TTL: high where the
    %   pattern is 1. Outputs no pattern drives sit at 0 V / low.
    %   The sweeps are timed from the protocol start, so a late sweep does
    %   not delay the ones after it. The output task is released when the
    %   protocol ends, so the scope can use the AOs again.

    properties
        Library = []                     % EPLibrary
        Acquisition = []                 % EPAcquisition (must be recording)
        Amplifiers = MultiClamp700B.empty
        Config = []                      % rigConfig(); [] = read it at run
        StatusFcn = []                   % f(runner) after every sweep and state change
        Verbose (1,1) logical = false
    end

    properties (SetAccess = private)
        State (1,1) string = "idle"      % idle / running / paused / stopping
        Protocol (1,1) string = ""
        Plan = struct([])
        Played (1,1) double = 0          % sweeps started
        LastError = []
        Stimulator = []
        Columns = struct("ao", strings(1, 0), "do", strings(1, 0))
    end

    properties (Access = private)
        Timer = []
        T0 = []
        Shift (1,1) double = 0           % s added to the plan by pauses
        PausedAt = NaN
    end

    methods
        function obj = EPProtocolRunner(opts)
            arguments
                opts.?EPProtocolRunner
            end
            for f = string(fieldnames(opts))'
                obj.(f) = opts.(f);
            end
        end

        function run(obj, name)
            %RUN Check the protocol against the rig and start it.
            if obj.State ~= "idle", error("EPProtocolRunner:busy", "Protocol %s is still running.", obj.Protocol); end
            if isempty(obj.Acquisition) || ~obj.Acquisition.IsRunning
                error("EPProtocolRunner:recording", "Start recording first: protocols are logged against the recording.");
            end
            c = obj.Config; if isempty(c), c = rigConfig(); end
            outs = rigOutputs(c);
            lib = obj.Library;
            pr = lib.protocol(name);
            [errs, ~] = lib.checkProtocol(pr);
            for s = unique([string.empty pr.steps.sweep])
                if ismember(s, lib.names("sweeps")), errs = [errs; lib.checkSweep(lib.sweep(s), outs)]; end %#ok<AGROW>
            end
            for p = unique(usedPatterns(lib, pr))
                errs = [errs; EPPattern.validate(lib.pattern(p))]; %#ok<AGROW>
            end
            if ~isempty(errs), error("EPProtocolRunner:check", "%s", strjoin(errs, newline)); end
            plan = lib.plan(name);
            % the lines this protocol uses, in a fixed order
            used = strings(1, 0);
            for s = unique([string.empty pr.steps.sweep])
                sw = lib.sweep(s); used = [used sw.outputs([sw.outputs.pattern] ~= "").output]; %#ok<AGROW>
            end
            for u = unique(used)
                if ~ismember(u, [outs.name]), error("EPProtocolRunner:output", "This rig has no output named %s (Settings).", u); end
            end
            o = outs(ismember([outs.name], used));
            cols.ao = unique([string.empty o([o.kind] ~= "do").line], "stable");
            cols.do = unique([string.empty o([o.kind] == "do").line], "stable");
            if isempty(cols.ao) && isempty(cols.do), error("EPProtocolRunner:empty", "Protocol %s drives no outputs.", name); end
            % every sweep must be playable now (modes, ranges)
            for e = plan
                obj.sweepVolts(e, outs, cols);
            end
            obj.Config = c;
            obj.Columns = cols;
            obj.Stimulator = EPStimulator(Acquisition=obj.Acquisition, AOChannels=cols.ao, DOLines=cols.do, ...
                MarkerLine=c.markerLine, Verbose=obj.Verbose);
            obj.Stimulator.prepare();             % building the task takes ~0.3 s: not on the clock
            obj.Protocol = name; obj.Plan = plan; obj.Played = 0; obj.LastError = [];
            obj.Shift = 0; obj.PausedAt = NaN;
            obj.Acquisition.logEvent("protocol", "start " + name, struct("protocol", name, ...
                "steps", numel(pr.steps), "sweeps", numel(plan), "seconds", plan(end).start));
            obj.State = "running";
            obj.T0 = tic;
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.02, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.tick(), ErrorFcn=@(~, e) obj.fail(e), Name="EPProtocolRunner");
            start(obj.Timer);
            obj.notify_();
        end

        function pause(obj)
            if obj.State ~= "running", return; end
            obj.State = "paused"; obj.PausedAt = toc(obj.T0);
            obj.notify_();
        end

        function resume(obj)
            if obj.State ~= "paused", return; end
            obj.Shift = obj.Shift + toc(obj.T0) - obj.PausedAt;
            obj.State = "running"; obj.PausedAt = NaN;
            obj.notify_();
        end

        function stop(obj)
            %STOP End after the sweep that is playing.
            if obj.State == "idle", return; end
            obj.State = "stopping";
            obj.notify_();
        end

        function abort(obj)
            %ABORT End now: stop the output and return to idle.
            if obj.State == "idle", return; end
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator)
                try, obj.Stimulator.setIdle(); catch, end
            end
            obj.finish("aborted");
        end

        function tf = isRunning(obj)
            tf = obj.State ~= "idle";
        end

        function s = progress(obj)
            %PROGRESS One line for the window.
            if obj.State == "idle"
                if ~isempty(obj.LastError), s = "Protocol stopped: " + obj.LastError.message;
                elseif obj.Protocol ~= "", s = sprintf("%s: done, %d sweeps", obj.Protocol, obj.Played);
                else, s = ""; end
                return
            end
            n = numel(obj.Plan);
            if obj.Played == 0, e = obj.Plan(1); else, e = obj.Plan(obj.Played); end
            nStep = sum([obj.Plan.step] == e.step);
            s = sprintf("%s: step %d, sweep %d of %d", obj.Protocol, e.step, e.repeat * (obj.Played > 0), nStep);
            if ~isnan(e.value), s = s + sprintf(" (%s %g)", e.change.field, e.value); end
            switch obj.State
                case "paused",   s = s + ", paused";
                case "stopping", s = s + ", stopping after this sweep";
                otherwise
                    if obj.Played < n
                        s = s + sprintf(", next in %.1f s", max(0, obj.Plan(obj.Played + 1).start + obj.Shift - toc(obj.T0)));
                    else
                        s = s + ", last sweep";
                    end
            end
        end

        function delete(obj)
            obj.killTimer();
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator), delete(obj.Stimulator); end
        end
    end

    methods (Static)
        function [V, info] = toVolts(Y, outs, rigOuts, cols, ampState)
            %TOVOLTS Pattern values (Y: nScans x n, outs(k).output / .units) to the
            %   stimulator's columns: the AO lines cols.ao in volts, then the DO
            %   lines cols.do as 0/1. ampState(channel) gives mode and sens
            %   (V/V in VC, A/V in IC) for amplifier commands.
            nA = numel(cols.ao);
            V = zeros(size(Y, 1), nA + numel(cols.do));
            info = struct("output", {}, "pattern", {}, "units", {}, "line", {}, "mode", {}, "sensitivity", {}, "peakV", {});
            for k = 1:numel(outs)
                j = find([rigOuts.name] == outs(k).output, 1);
                if isempty(j), error("EPProtocolRunner:output", "This rig has no output named %s.", outs(k).output); end
                o = rigOuts(j); y = Y(:, k);
                mode = ""; sens = NaN;
                switch o.kind
                    case "amp"
                        st = ampState(o.channel);
                        mode = st.mode; sens = st.sens;
                        need = struct("mV", "VC", "pA", "IC");
                        if ~isfield(need, outs(k).units)
                            error("EPProtocolRunner:units", "%s takes mV or pA, not %s.", o.name, outs(k).units);
                        end
                        if mode ~= need.(outs(k).units)
                            error("EPProtocolRunner:mode", "%s is in %s, but pattern %s is in %s (needs %s).", ...
                                o.name, mode, outs(k).pattern, outs(k).units, need.(outs(k).units));
                        end
                        if ~(sens > 0), error("EPProtocolRunner:sens", "%s: no command sensitivity.", o.name); end
                        if outs(k).units == "mV", v = y * 1e-3 / sens; else, v = y * 1e-12 / sens; end
                        col = find(cols.ao == o.line, 1);
                    case "ao"
                        if outs(k).units ~= o.units
                            error("EPProtocolRunner:units", "%s takes %s, but pattern %s is in %s.", o.name, o.units, outs(k).pattern, outs(k).units);
                        end
                        v = y / o.scale; sens = o.scale;
                        col = find(cols.ao == o.line, 1);
                    case "do"
                        if upper(outs(k).units) ~= "TTL"
                            error("EPProtocolRunner:units", "%s is a digital line: pattern %s must be TTL.", o.name, outs(k).pattern);
                        end
                        v = double(y > 0);
                        col = nA + find(cols.do == o.line, 1);
                end
                if isempty(col), error("EPProtocolRunner:line", "%s (%s) is not in the output task.", o.name, o.line); end
                if o.kind ~= "do" && any(abs(v) > 10)
                    error("EPProtocolRunner:range", "%s: pattern %s needs %.2f V; the AO range is +/-10 V.", ...
                        o.name, outs(k).pattern, max(abs(v)));
                end
                V(:, col) = v;
                info(end+1) = struct("output", o.name, "pattern", outs(k).pattern, "units", outs(k).units, ...
                    "line", o.line, "mode", mode, "sensitivity", sens, "peakV", max(abs(v))); %#ok<AGROW>
            end
        end
    end

    methods (Access = private)
        function [V, info, n] = sweepVolts(obj, e, outs, cols)
            rate = obj.Acquisition.Rate;
            [Y, o] = obj.Library.sweepValues(e.sweep, rate, e.patch);
            [V, info] = EPProtocolRunner.toVolts(Y, o, outs, cols, @(ch) obj.ampState(ch));
            n = size(V, 1);
        end

        function st = ampState(obj, ch)
            a = obj.Amplifiers([obj.Amplifiers.Channel] == ch);
            if isempty(a), error("EPProtocolRunner:amp", "MultiClamp channel %d is not open.", ch); end
            w = obj.Config; if isempty(w), w = rigConfig(); end
            w = w.amp([w.amp.channel] == ch);
            tg = [];
            try, tg = a(1).telegraph(); catch, end
            if isempty(tg), mode = a(1).getMode(); else, mode = tg.mode; end
            sens = NaN;
            if mode == "VC" && ~isempty(w), sens = w.vcCmdSensitivity; end
            if mode == "IC" && ~isempty(w), sens = w.icCmdSensitivity; end
            if ~isempty(tg) && tg.extCmdSensitivity > 0, sens = tg.extCmdSensitivity; end
            st = struct("mode", mode, "sens", sens);
        end

        function tick(obj)
            if ~isvalid(obj) || obj.State == "idle", return; end
            if ~obj.Acquisition.IsRunning
                obj.LastError = MException("EPProtocolRunner:recording", "the recording stopped");
                obj.abort(); return
            end
            if obj.State == "paused", return; end
            busy = obj.Stimulator.isBusy();
            if obj.State == "stopping" || obj.Played >= numel(obj.Plan)
                if ~busy, obj.finish(obj.State); end
                return
            end
            e = obj.Plan(obj.Played + 1);
            if busy || toc(obj.T0) < e.start + obj.Shift, return; end
            try
                [V, info] = obj.sweepVolts(e, rigOutputs(obj.Config), obj.Columns);
                d = struct("protocol", obj.Protocol, "step", e.step, "repeat", e.repeat, "sweep", e.sweep, ...
                    "changeField", e.change.field, "changePattern", e.change.pattern, "changeValue", e.value, ...
                    "outputs", info, "lines", [obj.Columns.ao obj.Columns.do]);
                if e.change.pattern == "", d = rmfield(d, ["changeField", "changePattern", "changeValue"]); end
                label = sprintf("%s step %d sweep %d", obj.Protocol, e.step, e.repeat);
                obj.Stimulator.play(V, label, d);
                obj.Played = obj.Played + 1;
            catch err
                obj.LastError = err;
                obj.finish("error");
                return
            end
            obj.notify_();
        end

        function fail(obj, e)
            obj.LastError = MException("EPProtocolRunner:timer", "%s", e.Data.message);
            obj.abort();
        end

        function finish(obj, how)
            obj.killTimer();
            if ~isempty(obj.Stimulator) && isvalid(obj.Stimulator)
                obj.Stimulator.wait(5); pause(0.2);    % let the task's stop event finish before deleting it
                delete(obj.Stimulator);
            end
            obj.Stimulator = [];
            d = struct("protocol", obj.Protocol, "played", obj.Played, "of", numel(obj.Plan), "how", how);
            if ~isempty(obj.LastError), d.error = string(obj.LastError.message); end
            try, obj.Acquisition.logEvent("protocol", "end " + obj.Protocol, d); catch, end
            obj.State = "idle";
            obj.notify_();
        end

        function killTimer(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer)
                stop(obj.Timer); delete(obj.Timer);
            end
            obj.Timer = [];
        end

        function notify_(obj)
            if ~isempty(obj.StatusFcn)
                try, obj.StatusFcn(obj); catch, end
            end
        end
    end
end

function p = usedPatterns(lib, pr)
p = strings(1, 0);
for s = unique([string.empty pr.steps.sweep])
    if ~ismember(s, lib.names("sweeps")), continue; end
    sw = lib.sweep(s);
    p = [p sw.outputs([sw.outputs.pattern] ~= "").pattern]; %#ok<AGROW>
end
end

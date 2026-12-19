classdef EPRig < handle
    %EPRIG Main rig window: Scope (test pulses) and Record (continuous, chart recorder).
    %
    %   app = EPRig();                       % opens the amplifiers from rigConfig
    %   app = EPRig(SaveDir="D:\data\cell1");
    %
    %   Scope tab: a repeating test pulse on the chosen channels (EPScope), with
    %   the averaged response, the fitted transient and live readouts. In voltage
    %   clamp: Rt (pipette resistance in the bath, seal resistance on contact),
    %   then Rs, Rm, Cm and holding current once in a cell. In current clamp:
    %   input resistance, tau, Cm and resting potential. Below each trace, Rt
    %   over time on a log axis, to follow the seal forming. Pulse size applies
    %   at once; channel or length changes restart the pulse.
    %
    %   Record tab: continuous acquisition of the chosen inputs to disk
    %   (EPAcquisition) with a scrolling chart of the last few seconds, in pA /
    %   mV from the amplifier's live settings. New file, notes (marked on the
    %   chart and logged against the scan) and amplifier changes are recorded.
    %
    %   The board has one analog input task at a time, so the scope stops when
    %   recording starts, and the scope cannot start while recording.
    %   Settings tab: the NI board, AI / AO wiring and MultiClamp serial
    %   (RigSettingsPanel); load and save them as JSON, and Apply to make them
    %   the active settings that rigConfig reads.
    %
    %   Protocols tab: output patterns (sums of pulse trains), sweeps (which
    %   pattern each output plays) and protocols (sweeps with repeats,
    %   intervals and a per-repeat change), saved as one JSON library
    %   (ProtocolsPanel, EPLibrary). A protocol runs during a recording
    %   (EPProtocolRunner) and every sweep is logged in it; the Record tab
    %   has a protocol picker and Run / Stop too.
    %   "RC check every (s)" on the Record tab plays the scope's test pulse (a
    %   burst of 5) at that interval while recording and shows Rs, Rm, Cm or
    %   Rin, tau, Cm per channel (EPRCCheck); each check is logged as an
    %   "rccheck" event. It pauses while a protocol runs.
    %   "Smart IV" on the Record tab (runSmartIV): an IV in current clamp that
    %   measures the cell, plans current steps for the requested mV per step from
    %   about -110 mV, adapts sweep by sweep and stops at full spiking
    %   (EPSmartIV, results in EPSmartIVView, logged as "smart iv" events).
    %
    %   Agent tab (runAgent): type a goal in plain English ("characterize the
    %   active and passive properties of this cell and its spontaneous
    %   inputs"); Claude proposes a plan, and once you approve it runs the
    %   rig's tools (RC check, mode and holding changes, Smart IV,
    %   spontaneous events, protocols) one at a time, adapting to the
    %   results, and writes a report next to the data (EPAgent, EPAgentRig).
    %   Amplifier changes ask first unless approved with the plan; the
    %   starting mode and holding are restored at the end. "Simulated cell"
    %   runs it on a model cell instead (EPAgentSim). Needs an Anthropic API
    %   key (ANTHROPIC_API_KEY) and internet.
    %
    %   "Amplifier..." opens MultiClampPanel on the same amplifier objects, so
    %   changes made there are logged in the recording.

    properties (SetAccess = private)
        Figure = []
        Amplifiers = MultiClamp700B.empty
        Scope = []
        Acq = []
        Chart = []
        Panel = []
        Settings = []                % RigSettingsPanel on the Settings tab
        Library = []                 % EPLibrary: patterns, sweeps, protocols
        Protocols = []               % ProtocolsPanel on the Protocols tab
        Runner = []                  % EPProtocolRunner
        RC = []                      % EPRCCheck: test pulses while recording
        Smart = []                   % EPSmartIV: the running smart button
        SmartView = []               % its results window
        Agent = []                   % EPAgent: the experiment agent (Agent tab)
        AgentRig = []                % its tools on this rig (EPAgentRig), when not simulated
    end

    properties (Access = private)
        UI = struct()
        Timer = []
        OwnsAmps = false
        Wiring = struct([])          % recordable inputs: label, ai, amp channel
        LastScopeDraw = []
    end

    methods
        function obj = EPRig(opts)
            arguments
                opts.Amplifiers = []
                opts.SaveDir (1,1) string = rigConfig().dataDir
                opts.Visible (1,1) logical = true
            end
            amps = opts.Amplifiers;
            if isempty(amps), amps = openRigAmplifiers(); obj.OwnsAmps = true; end
            obj.Amplifiers = amps;
            obj.Scope = EPScope(amps);
            obj.Scope.UpdateFcn = @(s, r) obj.onScope(r);
            obj.Acq = EPAcquisition(SaveDir=opts.SaveDir, Amplifier=amps, Verbose=false);
            obj.build(opts.Visible);
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.5, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.tick(), Name="EPRig");
            start(obj.Timer);
        end

        function startScope(obj)
            if obj.Acq.IsRunning
                obj.status("Recording: stop it before using the scope.", true);
                obj.UI.scopeRun.Value = false; return
            end
            chans = obj.scopeChannels();
            if isempty(chans)
                obj.status("Choose a channel for the scope.", true);
                obj.UI.scopeRun.Value = false; return
            end
            obj.Scope.stop();
            obj.Scope = EPScope(obj.Amplifiers(chans), PulseVCmV=obj.UI.vcStep.Value, ...
                PulseICpA=obj.UI.icStep.Value, PulseMs=obj.UI.pulseMs.Value, Averages=obj.UI.avg.Value);
            obj.Scope.UpdateFcn = @(s, r) obj.onScope(r);
            obj.layoutScope(chans);
            try
                obj.Scope.start();
            catch e
                obj.status("Scope: " + e.message, true);
                obj.UI.scopeRun.Value = false; return
            end
            obj.UI.scopeRun.Value = true; obj.UI.scopeRun.Text = "Stop";
            obj.status(sprintf("Scope running: channel %s", strjoin(string(chans), " + ")));
        end

        function stopScope(obj)
            obj.Scope.stop();
            obj.UI.scopeRun.Value = false; obj.UI.scopeRun.Text = "Start";
        end

        function startRecording(obj)
            if obj.Acq.IsRunning, return; end
            if obj.Scope.IsRunning, obj.stopScope(); end
            [ais, names] = obj.recordInputs();
            if isempty(ais) && obj.UI.di.Value == ""
                obj.status("Choose at least one input to record.", true);
                obj.UI.recRun.Value = false; return
            end
            a = obj.Acq;
            a.SaveDir = obj.UI.saveDir.Value;
            a.BaseName = obj.UI.baseName.Value;
            a.Rate = str2double(obj.UI.rate.Value);
            a.AIChannels = ais; a.AINames = names;
            di = strtrim(string(obj.UI.di.Value));
            if di == "", a.DILines = string.empty; a.DINames = string.empty;
            else, a.DILines = split(di, [",", " "])'; a.DILines(a.DILines == "") = []; a.DINames = string.empty;
            end
            if isempty(obj.Chart)
                obj.Chart = EPChart(obj.UI.chartPanel, WindowSeconds=obj.UI.window.Value);
            end
            obj.Chart.WindowSeconds = obj.UI.window.Value;
            a.DataAvailableFcn = @(x, first, acq) obj.onData(x, first, acq);
            try
                a.start();
            catch e
                obj.status("Record: " + e.message, true);
                obj.UI.recRun.Value = false; return
            end
            obj.setRC(obj.UI.rcOn.Value);
            obj.UI.recRun.Value = true; obj.UI.recRun.Text = "Stop recording";
            obj.UI.recRun.BackgroundColor = [0.85 0.2 0.2];
            obj.setRecordControls(false);
            obj.status("Recording to " + a.SaveDir);
        end

        function runProtocol(obj, name)
            %RUNPROTOCOL Start a protocol from the library (needs a recording).
            if ~isempty(obj.Protocols), obj.Library = obj.Protocols.Library; end
            if ~obj.Acq.IsRunning
                error("EPRig:recording", "Start recording first (Record tab): protocols are logged against the recording.");
            end
            if ~isempty(obj.Runner) && obj.Runner.isRunning()
                error("EPRig:protocol", "Protocol %s is still running.", obj.Runner.Protocol);
            end
            if obj.smartRunning(), error("EPRig:smart", "The smart IV is running."); end
            if isempty(obj.Runner) || ~isvalid(obj.Runner)
                obj.Runner = EPProtocolRunner(Library=obj.Library, Acquisition=obj.Acq, ...
                    Amplifiers=obj.Amplifiers, StatusFcn=@(r) obj.onProtocol(r));
            end
            obj.Runner.Library = obj.Library;
            obj.Runner.Config = [];               % the active settings, read at run
            if ~isempty(obj.RC), obj.RC.suspend(true); end      % the protocol needs the command outputs
            try
                obj.Runner.run(name);
            catch e
                if ~isempty(obj.RC), obj.RC.suspend(false); end
                rethrow(e);
            end
            if ~isempty(obj.Chart), obj.Chart.mark(obj.Acq.currentScanEstimate(), "protocol " + name, "note"); end
            obj.status("Protocol " + name + " started.");
        end

        function runSmartIV(obj, channel, stepMV, varargin)
            %RUNSMARTIV Smart IV in current clamp on one channel (needs a recording).
            %   app.runSmartIV(2, 10)   % 10 mV per subthreshold step
            %   app.runSmartIV(2, 10, Interval=2, StepMs=1000)   % other EPSmartIV settings
            if ~obj.Acq.IsRunning
                error("EPRig:recording", "Start recording first: the IV is analysed from the recording.");
            end
            if obj.smartRunning(), error("EPRig:smart", "The smart IV is already running."); end
            if ~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning()
                error("EPRig:protocol", "Protocol %s is running.", obj.Runner.Protocol);
            end
            recent = [];
            if ~isempty(obj.RC) && isvalid(obj.RC) && ~isempty(obj.RC.Results)
                r = obj.RC.Results([obj.RC.Results.channel] == channel);
                now = obj.Acq.currentScanEstimate() / obj.Acq.Rate;
                if ~isempty(r) && r(1).mode == "IC" && now - r(1).time < 30 && r(1).Rt > 0 ...
                        && obj.RC.PulseMs / 1000 >= 5 * r(1).tau      % long enough to reach steady state
                    recent = struct("Vrest", r(1).baseline, "Rin", r(1).Rt, "tau", r(1).tau, "Cm", r(1).Cm);
                end
            end
            if ~isempty(obj.Smart) && isvalid(obj.Smart), delete(obj.Smart); end
            obj.Smart = EPSmartIV(varargin{:}, Acquisition=obj.Acq, Amplifiers=obj.Amplifiers, Channel=channel, ...
                StepMV=stepMV, Recent=recent);
            if ~isempty(obj.RC), obj.RC.suspend(true); end      % the IV needs the command output
            try
                obj.Smart.start();
            catch e
                if ~isempty(obj.RC), obj.RC.suspend(false); end
                rethrow(e);
            end
            if ~isempty(obj.SmartView) && isvalid(obj.SmartView), delete(obj.SmartView); end
            obj.SmartView = EPSmartIVView(obj.Smart, Visible=obj.Figure.Visible == "on");
            obj.UI.smartMarked = 0;
            obj.Smart.UpdateFcn = @(r) obj.onSmart(r);
            obj.onSmart(obj.Smart);
            if ~isempty(obj.Chart), obj.Chart.mark(obj.Acq.currentScanEstimate(), sprintf("IV ch%d", channel), "note"); end
            obj.status(sprintf("Smart IV started on channel %d.", channel));
        end

        function stopSmart(obj)
            %STOPSMART End the smart IV after the current sweep.
            if obj.smartRunning(), obj.Smart.stop(); end
        end

        function tf = smartRunning(obj)
            tf = ~isempty(obj.Smart) && isvalid(obj.Smart) && obj.Smart.isRunning();
        end

        function ag = runAgent(obj, goal, opts)
            %RUNAGENT Start the experiment agent on a goal (the Agent tab's Ask button).
            %   app.runAgent("Characterize this cell's passive and active properties", Channel=2)
            %   app.runAgent(goal, Simulated=true)          % on a model cell, no amplifier changes
            %   Options: Channel, Simulated, Context (struct: cell, internal, bath,
            %   temperature; default the tab's fields), MaxMinutes, MaxTools,
            %   MaxDollars, HealthChecks, Client (default EPClaudeClient), AutoAnswer.
            arguments
                obj
                goal (1,1) string
                opts.Channel (1,1) double = obj.UI.agentCh.Value
                opts.Simulated (1,1) logical = obj.UI.agentSim.Value
                opts.Context = []
                opts.MaxMinutes (1,1) double = obj.UI.agentMinutes.Value
                opts.MaxTools (1,1) double = 60
                opts.MaxDollars (1,1) double = obj.UI.agentDollars.Value
                opts.HealthChecks (1,1) logical = true
                opts.Client = []
                opts.AutoAnswer = []
            end
            if obj.agentRunning(), error("EPRig:agent", "The agent is already running."); end
            ctx = opts.Context;
            if isempty(ctx)
                u = obj.UI;
                ctx = struct("cell", string(u.agentCell.Value), "internal", string(u.agentInternal.Value), ...
                    "bath", string(u.agentBath.Value), "temperature", string(u.agentTemp.Value));
            end
            if opts.Simulated
                dir = string(obj.UI.saveDir.Value); if ~isfolder(dir), dir = string(tempdir); end
                backend = EPAgentSim(Channel=opts.Channel, OutDir=dir, HealthChecks=opts.HealthChecks);
                obj.AgentRig = [];
            else
                if ~obj.Acq.IsRunning
                    error("EPRig:recording", "Start recording first (Record tab): the agent's experiments are logged in the recording.");
                end
                if obj.smartRunning() || (~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning())
                    error("EPRig:busy", "A protocol or the smart IV is running.");
                end
                backend = EPAgentRig(obj, opts.Channel);
                backend.HealthChecks = opts.HealthChecks;
                obj.AgentRig = backend;
            end
            client = opts.Client;
            if isempty(client), client = EPClaudeClient(); end
            if ~isempty(obj.Agent) && isvalid(obj.Agent), delete(obj.Agent); end
            obj.Agent = EPAgent(Client=client, Backend=backend, Context=ctx, MaxMinutes=opts.MaxMinutes, ...
                MaxTools=opts.MaxTools, MaxDollars=opts.MaxDollars, HealthChecks=opts.HealthChecks, ...
                AutoAnswer=opts.AutoAnswer, UpdateFcn=@(a) obj.onAgent(a));
            obj.UI.agentAsked = 0;
            try, setpref("sabalab_ep", "agentContext", ctx); catch, end
            obj.Agent.start(goal);
            if ~isempty(obj.Chart) && ~opts.Simulated
                obj.Chart.mark(obj.Acq.currentScanEstimate(), "agent", "note");
            end
            ag = obj.Agent;
        end

        function stopAgent(obj)
            if obj.agentRunning(), obj.Agent.stop(); end
        end

        function tf = agentRunning(obj)
            tf = ~isempty(obj.Agent) && isvalid(obj.Agent) && obj.Agent.isRunning();
        end

        function stopProtocol(obj)
            %STOPPROTOCOL End the protocol after the sweep that is playing.
            if ~isempty(obj.Runner) && isvalid(obj.Runner), obj.Runner.stop(); end
        end

        function pauseProtocol(obj)
            %PAUSEPROTOCOL Pause, or resume if paused.
            if isempty(obj.Runner) || ~isvalid(obj.Runner), return; end
            if obj.Runner.State == "paused", obj.Runner.resume(); else, obj.Runner.pause(); end
        end

        function setRC(obj, on)
            %SETRC Turn the RC check on or off (it runs while recording).
            obj.UI.rcOn.Value = on;
            if ~isempty(obj.RC) && isvalid(obj.RC), obj.RC.stop(); delete(obj.RC); end
            obj.RC = [];
            if ~on || ~obj.Acq.IsRunning, return; end
            names = string({obj.Wiring([obj.UI.inputs.Value]).name});
            chans = double(extractBetween(names(endsWith(names, "_primary")), "ch", "_primary"));
            if isempty(chans), obj.status("RC check: record a channel's primary output.", true); return; end
            obj.RC = EPRCCheck(Acquisition=obj.Acq, Amplifiers=obj.Amplifiers, Channels=chans, ...
                Period=obj.UI.rcPeriod.Value, PulseVCmV=obj.UI.vcStep.Value, PulseICpA=obj.UI.icStep.Value, ...
                PulseMs=obj.UI.pulseMs.Value, UpdateFcn=@(rc) obj.onRC(rc));
            if ~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning(), obj.RC.suspend(true); end
            obj.RC.start();
            obj.UI.rcInfo.Text = sprintf("RC check every %g s on channel %s: first in about 1 s", ...
                obj.RC.Period, strjoin(string(chans), " + "));
        end

        function stopRecording(obj)
            if obj.agentRunning() && ~isempty(obj.AgentRig), obj.Agent.stop("the recording stopped"); end
            if obj.smartRunning(), obj.Smart.abort(); end
            if ~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning()
                obj.Runner.abort();
            end
            if ~isempty(obj.RC) && isvalid(obj.RC), obj.RC.stop(); delete(obj.RC); end
            obj.RC = [];
            if obj.Acq.IsRunning, obj.Acq.stop(); end
            obj.UI.recRun.Value = false; obj.UI.recRun.Text = "Record";
            obj.UI.recRun.BackgroundColor = [0.96 0.96 0.96];
            obj.setRecordControls(true);
            obj.status(sprintf("Stopped: %d scans (%.1f s) in %d file(s).", obj.Acq.ScansAcquired, ...
                obj.Acq.ScansAcquired / obj.Acq.Rate, obj.Acq.FileIndex));
        end

        function addNote(obj, text)
            if nargin < 2, text = string(obj.UI.note.Value); end
            if ~obj.Acq.IsRunning || text == "", return; end
            scan = obj.Acq.currentScanEstimate();
            obj.Acq.writeEvent(scan, "note", text, struct());
            if ~isempty(obj.Chart), obj.Chart.mark(scan, text, "note"); end
            obj.UI.note.Value = "";
            obj.status(sprintf("Note at %.2f s: %s", scan / obj.Acq.Rate, text));
        end

        function openAmplifierPanel(obj)
            if ~isempty(obj.Panel) && isvalid(obj.Panel) && isvalid(obj.Panel.Figure)
                figure(obj.Panel.Figure); return
            end
            obj.Panel = MultiClampPanel(obj.Amplifiers);
        end

        function u = controls(obj)
            %CONTROLS The window's controls, for scripting and tests.
            u = obj.UI;
        end

        function close(obj)
            delete(obj);
        end

        function delete(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            if ~isempty(obj.Agent) && isvalid(obj.Agent)
                obj.Agent.UpdateFcn = []; try, obj.Agent.stop("the rig window closed"); catch, end
                delete(obj.Agent);
            end
            if ~isempty(obj.AgentRig) && isvalid(obj.AgentRig), delete(obj.AgentRig); end
            try, obj.Scope.stop(); catch, end
            if ~isempty(obj.Runner) && isvalid(obj.Runner), try, obj.Runner.abort(); catch, end, delete(obj.Runner); end
            if ~isempty(obj.Smart) && isvalid(obj.Smart), try, obj.Smart.abort(); catch, end, delete(obj.Smart); end
            if ~isempty(obj.SmartView) && isvalid(obj.SmartView), delete(obj.SmartView); end
            if ~isempty(obj.RC) && isvalid(obj.RC), delete(obj.RC); end
            if ~isempty(obj.Protocols) && isvalid(obj.Protocols), delete(obj.Protocols); end
            try, if obj.Acq.IsRunning, obj.Acq.stop(); end, catch, end
            if ~isempty(obj.Panel) && isvalid(obj.Panel), delete(obj.Panel); end
            if ~isempty(obj.Settings) && isvalid(obj.Settings), delete(obj.Settings); end
            if ~isempty(obj.Figure) && isvalid(obj.Figure)
                obj.Figure.CloseRequestFcn = ""; delete(obj.Figure);
            end
            if obj.OwnsAmps, delete(obj.Amplifiers); end
        end
    end

    methods (Access = private)
        %% layout
        function build(obj, visible)
            f = uifigure(Name="sabalab_ep", Position=[60 60 1280 820], Visible=visible);
            f.CloseRequestFcn = @(~, ~) delete(obj);
            obj.Figure = f;
            g = uigridlayout(f, [3 1], RowHeight={30, "1x", 22}, Padding=[6 6 6 4], RowSpacing=4);
            top = uigridlayout(g, [1 4], ColumnWidth={120, "1x", 200, 120}, Padding=[0 0 0 0]);
            uilabel(top, Text="sabalab_ep", FontWeight="bold", FontSize=14);
            obj.UI.ampInfo = uilabel(top, Text="", FontColor=[0.3 0.3 0.3]);
            obj.UI.recInfo = uilabel(top, Text="", HorizontalAlignment="right", FontWeight="bold");
            uibutton(top, Text="Amplifier...", ButtonPushedFcn=@(~, ~) obj.openAmplifierPanel());
            tg = uitabgroup(g);
            obj.UI.tabs = tg;
            obj.UI.scopeTab = uitab(tg, Title="Scope");
            obj.UI.recordTab = uitab(tg, Title="Record");
            obj.UI.protocolsTab = uitab(tg, Title="Protocols");
            obj.UI.agentTab = uitab(tg, Title="Agent");
            obj.UI.settingsTab = uitab(tg, Title="Settings");
            tg.SelectionChangedFcn = @(~, e) obj.onTab(e.NewValue);
            obj.UI.status = uilabel(g, Text="", FontColor=[0.3 0.3 0.3]);
            try
                obj.Library = EPLibrary();
            catch e
                obj.Library = EPLibrary("example");
                warning("EPRig:library", "Could not read %s: %s", EPLibrary.defaultFile(), e.message);
            end
            obj.buildScope(obj.UI.scopeTab);
            obj.buildRecord(obj.UI.recordTab);
            obj.Protocols = ProtocolsPanel(obj.UI.protocolsTab, Library=obj.Library, ...
                RunFcn=@(name) obj.runProtocol(name), PauseFcn=@() obj.pauseProtocol(), ...
                StopFcn=@() obj.stopProtocol(), ChangedFcn=@() obj.fillProtocolList());
            obj.fillProtocolList();
            obj.buildAgent(obj.UI.agentTab);
            obj.Settings = RigSettingsPanel(obj.UI.settingsTab, ApplyFcn=@(c) obj.applySettings(c), ...
                CanApplyFcn=@() obj.busyReason());
            obj.showRigInfo();
        end

        function why = busyReason(obj)
            why = "";
            if obj.Acq.IsRunning, why = "stop recording first"; end
        end

        function fillProtocolList(obj)
            % the Record tab's protocol picker follows the library
            if ~isempty(obj.Protocols) && isvalid(obj.Protocols), obj.Library = obj.Protocols.Library; end   % Load... replaces it
            if ~isfield(obj.UI, "protocol") || ~isvalid(obj.UI.protocol), return; end
            n = obj.Library.names("protocols");
            v = string(obj.UI.protocol.Value);
            if isempty(n), obj.UI.protocol.Items = "(no protocols)"; obj.UI.protocol.ItemsData = ""; obj.UI.protocol.Value = ""; return; end
            obj.UI.protocol.Items = n; obj.UI.protocol.ItemsData = n;
            if ismember(v, n), obj.UI.protocol.Value = v; else, obj.UI.protocol.Value = n(1); end
        end

        function onData(obj, x, first, acq)
            % each recorded block: the chart, and the RC check's analysis
            obj.Chart.addBlock(x, first, acq);
            if ~isempty(obj.RC) && isvalid(obj.RC), obj.RC.addBlock(x, first, acq); end
            if ~isempty(obj.Smart) && isvalid(obj.Smart), obj.Smart.addBlock(x, first, acq); end
            if ~isempty(obj.AgentRig) && isvalid(obj.AgentRig), obj.AgentRig.addBlock(x, first, acq); end
        end

        function onRC(obj, rc)
            % a check was analysed: one readout per channel
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            s = strings(0);
            for r = rc.Results
                t = r.time; ts = sprintf("%02d:%04.1f", floor(t / 60), mod(t, 60));
                s(end+1) = sprintf("Ch%d %s at %s\n%s", r.channel, r.mode, ts, readout(r)); %#ok<AGROW>
            end
            if rc.Suspended, s(end+1) = "(paused during the protocol)"; end
            obj.UI.rcInfo.Text = strjoin(s, newline);
        end

        function smartPushed(obj)
            if obj.smartRunning(), obj.stopSmart(); return; end
            try
                obj.runSmartIV(obj.UI.smartCh.Value, obj.UI.smartStep.Value);
            catch e
                obj.status("Smart IV: " + e.message, true);
            end
        end

        function onSmart(obj, r)
            % the smart IV played or analysed a sweep, or changed state
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            obj.UI.smartInfo.Text = r.progress();
            if ~isempty(obj.SmartView) && isvalid(obj.SmartView), obj.SmartView.update(r); end
            if r.SweepCount > obj.UI.smartMarked && r.State ~= "idle" && ~isempty(obj.Chart)
                obj.UI.smartMarked = r.SweepCount;
                obj.Chart.mark(obj.Acq.currentScanEstimate(), sprintf("iv%d", r.SweepCount), "stim");
            end
            if r.State == "idle"
                if ~isempty(obj.RC) && isvalid(obj.RC) && obj.RC.Suspended, obj.RC.suspend(false); end
                obj.UI.smartRun.Text = "Run IV"; obj.UI.smartCh.Enable = "on"; obj.UI.smartStep.Enable = "on";
                obj.UI.smartInfo.Text = "IV: " + r.StopReason;
                if r.SavedFile ~= "" && ~isempty(obj.SmartView) && isvalid(obj.SmartView)
                    [d, n] = fileparts(r.SavedFile);
                    try, obj.SmartView.savePNG(fullfile(d, n + ".png")); catch, end
                end
                bad = startsWith(r.StopReason, ["error", "aborted", "recording"]);
                obj.status("Smart IV: " + r.StopReason, bad);
            else
                obj.UI.smartRun.Text = "Stop IV"; obj.UI.smartCh.Enable = "off"; obj.UI.smartStep.Enable = "off";
            end
        end

        function recordRunPushed(obj)
            if ~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning()
                obj.stopProtocol(); return
            end
            try
                obj.runProtocol(string(obj.UI.protocol.Value));
            catch e
                obj.status("Protocol: " + e.message, true);
            end
        end

        function onProtocol(obj, r)
            % runner state changed or a sweep started
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            txt = r.progress();
            obj.Protocols.setRunState(r.State, txt);
            obj.UI.protoInfo.Text = txt;
            if r.State == "idle"
                if ~isempty(obj.RC) && isvalid(obj.RC) && obj.RC.Suspended, obj.RC.suspend(false); end
                obj.UI.protoRun.Text = "Run"; obj.UI.protocol.Enable = "on";
                if ~isempty(r.LastError), obj.status("Protocol stopped: " + r.LastError.message, true);
                else, obj.status(txt); end
            else
                obj.UI.protoRun.Text = "Stop protocol"; obj.UI.protocol.Enable = "off";
            end
            if r.Played > 0 && r.State ~= "idle" && ~isempty(obj.Chart) && isfield(obj.UI, "lastPlayed") && obj.UI.lastPlayed ~= r.Played
                e = r.Plan(r.Played);
                obj.Chart.mark(obj.Acq.currentScanEstimate(), sprintf("%d.%d", e.step, e.repeat), "stim");
            end
            obj.UI.lastPlayed = r.Played;
        end

        function applySettings(obj, c)
            % New board / wiring / amplifier from the Settings tab: rebuild what depends on them.
            if obj.Scope.IsRunning, obj.stopScope(); end
            have = [obj.Amplifiers.Channel];
            want = [c.amp.channel];
            sameAmp = ~isempty(obj.Amplifiers) && isequal(sort(have), sort(want)) && ...
                (c.ampSerial == "" || string(obj.Amplifiers(1).SerialNumber) == c.ampSerial);
            if ~sameAmp
                if ~isempty(obj.Panel) && isvalid(obj.Panel), delete(obj.Panel); obj.Panel = []; end
                if obj.OwnsAmps, delete(obj.Amplifiers); end
                obj.Amplifiers = openRigAmplifiers();
                obj.OwnsAmps = true;
            end
            obj.Scope = EPScope(obj.Amplifiers);
            obj.Scope.UpdateFcn = @(s, r) obj.onScope(r);
            obj.Acq.Amplifier = obj.Amplifiers;
            obj.Acq.SaveDir = c.dataDir;
            if ~isempty(obj.Runner) && isvalid(obj.Runner), delete(obj.Runner); end
            obj.Runner = [];                 % made again with the new amplifiers at the next run
            obj.Protocols.refreshAll();      % outputs may have changed
            if ~isempty(obj.Chart), delete(obj.Chart); obj.Chart = []; end
            delete(obj.UI.scopeTab.Children);
            delete(obj.UI.recordTab.Children);
            obj.buildScope(obj.UI.scopeTab);
            obj.buildRecord(obj.UI.recordTab);
            obj.fillProtocolList();
            obj.showRigInfo();
            obj.status("Settings applied.");
        end

        function showRigInfo(obj)
            c = rigConfig();
            dev = "not connected";
            try, dev = findNIDevice(c.niSerial); catch, end
            obj.UI.ampInfo.Text = sprintf("Board SN %s (%s)   MultiClamp %s, channel %s   settings: %s", ...
                c.niSerial, dev, c.ampSerial, strjoin(string([obj.Amplifiers.Channel]), ", "), c.source);
        end

        function buildScope(obj, tab)
            g = uigridlayout(tab, [1 2], ColumnWidth={210, "1x"}, Padding=[6 6 6 6]);
            c = uigridlayout(g, [14 2], RowHeight=repmat({24}, 1, 14), ColumnWidth={"1x", 70}, RowSpacing=6);
            lab = uilabel(c, Text="Channels", FontWeight="bold"); lab.Layout.Column = [1 2];
            obj.UI.scopeCh = gobjects(1, numel(obj.Amplifiers));
            for k = 1:numel(obj.Amplifiers)
                cb = uicheckbox(c, Text=sprintf("Channel %d", obj.Amplifiers(k).Channel), Value=true, ...
                    ValueChangedFcn=@(~, ~) obj.restartScope());
                cb.Layout.Column = [1 2];
                obj.UI.scopeCh(k) = cb;
            end
            lab = uilabel(c, Text="Test pulse", FontWeight="bold"); lab.Layout.Column = [1 2];
            uilabel(c, Text="VC step (mV)");
            obj.UI.vcStep = uispinner(c, Value=5, Limits=[-100 100], Step=1, ...
                ValueChangedFcn=@(s, ~) obj.setScope("PulseVCmV", s.Value));
            uilabel(c, Text="IC step (pA)");
            obj.UI.icStep = uispinner(c, Value=-50, Limits=[-2000 2000], Step=10, ...
                ValueChangedFcn=@(s, ~) obj.setScope("PulseICpA", s.Value));
            uilabel(c, Text="Step length (ms)");
            obj.UI.pulseMs = uispinner(c, Value=10, Limits=[1 500], Step=1, ...
                ValueChangedFcn=@(~, ~) obj.restartScope());
            uilabel(c, Text="Average (pulses)");
            obj.UI.avg = uispinner(c, Value=4, Limits=[1 100], Step=1, RoundFractionalValues="on", ...
                ValueChangedFcn=@(s, ~) obj.setScope("Averages", s.Value));
            obj.UI.scopeRun = uibutton(c, "state", Text="Start", FontWeight="bold", ...
                ValueChangedFcn=@(s, ~) obj.toggleScope(s.Value));
            obj.UI.scopeRun.Layout.Column = [1 2];
            b = uibutton(c, Text="Clear trend", ButtonPushedFcn=@(~, ~) obj.clearTrend());
            b.Layout.Column = [1 2];
            obj.UI.scopeArea = uigridlayout(g, [3 1], Padding=[0 0 0 0]);
            obj.layoutScope(1:numel(obj.Amplifiers));
        end

        function layoutScope(obj, chans)
            area = obj.UI.scopeArea;
            delete(area.Children);
            n = numel(chans);
            obj.UI.scope = struct("channel", {}, "ax", {}, "trace", {}, "fit", {}, "read", {}, "trendAx", {}, "trend", {});
            if n == 0
                area.ColumnWidth = {"1x"}; area.RowHeight = {"1x", 64, 170};
                msg = uilabel(area, FontSize=14, HorizontalAlignment="center", WordWrap="on", Text= ...
                    "No amplifier channel is open. Start MultiClamp Commander, then press Apply on the Settings tab.");
                msg.Layout.Row = 1;
                return
            end
            area.ColumnWidth = repmat({"1x"}, 1, n);
            area.RowHeight = {"1x", 64, 170};
            for j = 1:n
                ch = obj.Amplifiers(chans(j)).Channel;
                ax = uiaxes(area); ax.Layout.Row = 1; ax.Layout.Column = j;
                title(ax, sprintf("Channel %d", ch)); xlabel(ax, "ms");
                ax.XGrid = "on"; ax.YGrid = "on"; ax.Box = "on";
                disableDefaultInteractivity(ax);
                tr = line(ax, NaN, NaN, Color=[0 0 0]);
                ft = line(ax, NaN, NaN, Color=[0.85 0.2 0.2], LineWidth=1.5);
                rd = uilabel(area, Text="", FontSize=15, FontName="Consolas", VerticalAlignment="top", WordWrap="on");
                rd.Layout.Row = 2; rd.Layout.Column = j;
                tax = uiaxes(area); tax.Layout.Row = 3; tax.Layout.Column = j;
                tax.YScale = "log"; tax.XGrid = "on"; tax.YGrid = "on"; tax.Box = "on";
                ylabel(tax, "Rt (MΩ)"); xlabel(tax, "s");
                disableDefaultInteractivity(tax);
                tl = line(tax, NaN, NaN, Color=[0 0.45 0.74], Marker=".", LineStyle="-");
                obj.UI.scope(j) = struct("channel", ch, "ax", ax, "trace", tr, "fit", ft, ...
                    "read", rd, "trendAx", tax, "trend", tl);
            end
        end

        function buildRecord(obj, tab)
            g = uigridlayout(tab, [1 2], ColumnWidth={250, "1x"}, Padding=[6 6 6 6]);
            cfg = rigConfig();
            w = struct("label", {}, "ai", {}, "name", {});
            for a = cfg.amp
                if ~isnan(a.aiPrimary), w(end+1) = struct("label", sprintf("Ch%d primary (AI%d)", a.channel, a.aiPrimary), ...
                        "ai", a.aiPrimary, "name", sprintf("ch%d_primary", a.channel)); end %#ok<AGROW>
                if ~isnan(a.aiSecondary), w(end+1) = struct("label", sprintf("Ch%d secondary (AI%d)", a.channel, a.aiSecondary), ...
                        "ai", a.aiSecondary, "name", sprintf("ch%d_secondary", a.channel)); end %#ok<AGROW>
            end
            obj.Wiring = w;
            nRows = 24 + numel(w);
            c = uigridlayout(g, [nRows 2], RowHeight=repmat({24}, 1, nRows), ColumnWidth={"1x", 90}, RowSpacing=6, ...
                Scrollable="on");
            lab = uilabel(c, Text="Save to", FontWeight="bold"); lab.Layout.Column = [1 2];
            obj.UI.saveDir = uieditfield(c, Value=obj.Acq.SaveDir);
            uibutton(c, Text="Browse...", ButtonPushedFcn=@(~, ~) obj.browse());
            uilabel(c, Text="File name");
            obj.UI.baseName = uieditfield(c, Value="ep");
            lab = uilabel(c, Text="Inputs", FontWeight="bold"); lab.Layout.Column = [1 2];
            obj.UI.inputs = gobjects(1, numel(w));
            for k = 1:numel(w)
                cb = uicheckbox(c, Text=w(k).label, Value=true); cb.Layout.Column = [1 2];
                obj.UI.inputs(k) = cb;
            end
            uilabel(c, Text="Other AIs (e.g. 4 5)");
            obj.UI.extraAI = uieditfield(c, Value="");
            uilabel(c, Text="Digital lines");
            obj.UI.di = uieditfield(c, Value="", Placeholder="port0/line0:2");
            uilabel(c, Text="Rate (Hz)");
            obj.UI.rate = uidropdown(c, Items=["10000", "20000", "50000"], Value="10000");
            uilabel(c, Text="Window (s)");
            obj.UI.window = uispinner(c, Value=10, Limits=[1 120], Step=1, ...
                ValueChangedFcn=@(s, ~) obj.setWindow(s.Value));
            obj.UI.autoY = uicheckbox(c, Text="Autoscale Y", Value=true, ...
                ValueChangedFcn=@(s, ~) obj.setAutoY(s.Value));
            obj.UI.autoY.Layout.Column = [1 2];
            obj.UI.rcOn = uicheckbox(c, Text="RC check every (s)", Value=false, ...
                Tooltip="Test pulses while recording, with the Scope tab's pulse size and length; Rs, Rm, Cm are logged", ...
                ValueChangedFcn=@(s, ~) obj.setRC(s.Value));
            obj.UI.rcPeriod = uispinner(c, Value=10, Limits=[1 3600], Step=1, ...
                ValueChangedFcn=@(s, ~) obj.setRCPeriod(s.Value));
            obj.UI.rcInfo = uilabel(c, Text="", WordWrap="on", VerticalAlignment="top", FontSize=11);
            obj.UI.rcInfo.Layout.Column = [1 2];
            c.RowHeight{obj.UI.rcInfo.Layout.Row} = 84;          % two channels, two lines each
            obj.UI.recRun = uibutton(c, "state", Text="Record", FontWeight="bold", ...
                ValueChangedFcn=@(s, ~) obj.toggleRecord(s.Value));
            obj.UI.recRun.Layout.Column = [1 2];
            obj.UI.newFile = uibutton(c, Text="New file", Enable="off", ...
                ButtonPushedFcn=@(~, ~) obj.newFile());
            obj.UI.newFile.Layout.Column = [1 2];
            obj.UI.note = uieditfield(c, Value="", Placeholder="note", ...
                ValueChangedFcn=@(~, ~) obj.addNote());
            obj.UI.markBtn = uibutton(c, Text="Mark", Enable="off", ButtonPushedFcn=@(~, ~) obj.addNote());
            lab = uilabel(c, Text="Protocol", FontWeight="bold"); lab.Layout.Column = [1 2];
            obj.UI.protocol = uidropdown(c, Items="(no protocols)", ItemsData="");
            obj.UI.protoRun = uibutton(c, Text="Run", ButtonPushedFcn=@(~, ~) obj.recordRunPushed());
            obj.UI.protoInfo = uilabel(c, Text="", FontColor=[0 0.4 0.7], WordWrap="on");
            obj.UI.protoInfo.Layout.Column = [1 2];
            lab = uilabel(c, Text="Smart IV (current clamp)", FontWeight="bold"); lab.Layout.Column = [1 2];
            uilabel(c, Text="Channel");
            chs = [cfg.amp.channel];
            obj.UI.smartCh = uidropdown(c, Items="Ch" + string(chs), ItemsData=chs, Value=chs(end));
            uilabel(c, Text="mV per step");
            obj.UI.smartStep = uispinner(c, Value=10, Limits=[2 50], Step=1, ...
                Tooltip="Target change in Vm between subthreshold sweeps");
            obj.UI.smartRun = uibutton(c, Text="Run IV", ...
                Tooltip="Measures the cell, then steps from about -110 mV to full spiking (needs a recording and current clamp)", ...
                ButtonPushedFcn=@(~, ~) obj.smartPushed());
            obj.UI.smartRun.Layout.Column = [1 2];
            obj.UI.smartInfo = uilabel(c, Text="", FontColor=[0 0.4 0.7], WordWrap="on");
            obj.UI.smartInfo.Layout.Column = [1 2];
            c.RowHeight{obj.UI.smartInfo.Layout.Row} = 36;
            obj.UI.fileInfo = uilabel(c, Text="", WordWrap="on", FontColor=[0.3 0.3 0.3]);
            obj.UI.fileInfo.Layout.Column = [1 2];
            obj.UI.chartPanel = uipanel(g, BorderType="none");
        end

        function buildAgent(obj, tab)
            g = uigridlayout(tab, [1 2], ColumnWidth={380, "1x"}, Padding=[6 6 6 6]);
            ctx = struct("cell", "", "internal", "", "bath", "", "temperature", "");
            try, ctx = getpref("sabalab_ep", "agentContext", ctx); catch, end
            c = uigridlayout(g, [17 2], ColumnWidth={100, "1x"}, RowSpacing=6, ...
                RowHeight={20, 24, 24, 24, 24, 24, 24, 24, 24, 20, 120, 28, 30, 60, 28, "1x", 30});
            lab = uilabel(c, Text="Context (sent with every goal)", FontWeight="bold"); lab.Layout.Column = [1 2];
            uilabel(c, Text="Cell / prep");
            obj.UI.agentCell = uieditfield(c, Value=ctx.cell, Placeholder="e.g. CA1 pyramidal, acute slice, P30 mouse");
            uilabel(c, Text="Internal");
            obj.UI.agentInternal = uieditfield(c, Value=ctx.internal, Placeholder="e.g. K-gluconate, ECl about -70 mV");
            uilabel(c, Text="Bath / drugs");
            obj.UI.agentBath = uieditfield(c, Value=ctx.bath, Placeholder="e.g. ACSF, no blockers");
            uilabel(c, Text="Temperature");
            obj.UI.agentTemp = uieditfield(c, Value=ctx.temperature, Placeholder="e.g. 32 C");
            cfg = rigConfig(); chs = [cfg.amp.channel];
            uilabel(c, Text="Channel");
            obj.UI.agentCh = uidropdown(c, Items="Ch" + string(chs), ItemsData=chs, Value=chs(end));
            obj.UI.agentSim = uicheckbox(c, Text="Simulated cell (no recording or amplifier needed)", Value=false);
            obj.UI.agentSim.Layout.Column = [1 2];
            uilabel(c, Text="Limit (min)");
            obj.UI.agentMinutes = uispinner(c, Value=30, Limits=[2 240], Step=5);
            uilabel(c, Text="Limit (US$)");
            obj.UI.agentDollars = uispinner(c, Value=5, Limits=[0.5 100], Step=0.5, ValueDisplayFormat="$%.2f");
            lab = uilabel(c, Text="Goal", FontWeight="bold"); lab.Layout.Column = [1 2];
            obj.UI.agentGoal = uitextarea(c, Value="Run a series of experiments to characterize the active and passive " + ...
                "properties of this cell and of its spontaneous inputs.");
            obj.UI.agentGoal.Layout.Column = [1 2];
            b = uigridlayout(c, [1 3], Padding=[0 0 0 0], ColumnSpacing=6); b.Layout.Column = [1 2];
            obj.UI.agentAsk = uibutton(b, Text="Ask Claude", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.agentAskPushed());
            obj.UI.agentPause = uibutton(b, Text="Pause", Enable="off", ButtonPushedFcn=@(~, ~) obj.agentPausePushed());
            obj.UI.agentStop = uibutton(b, Text="Stop", Enable="off", ButtonPushedFcn=@(~, ~) obj.stopAgent());
            [~, kind] = EPClaudeClient.credentials();
            keyTxt = "API key: found"; if kind == "token", keyTxt = "Signed in with ant"; end
            if kind == "", keyTxt = "No API key: set ANTHROPIC_API_KEY (or setSecret(""anthropic"")) and restart."; end
            obj.UI.agentKey = uilabel(c, Text=keyTxt, WordWrap="on", FontSize=11, ...
                FontColor=ifelse(kind == "", [0.8 0.1 0.1], [0.3 0.3 0.3]));
            obj.UI.agentKey.Layout.Column = [1 2];
            obj.UI.agentStatus = uilabel(c, Text="", WordWrap="on", VerticalAlignment="top", FontColor=[0 0.4 0.7]);
            obj.UI.agentStatus.Layout.Column = [1 2];
            obj.UI.agentReport = uibutton(c, Text="Open report", Enable="off", ButtonPushedFcn=@(~, ~) obj.openAgentReport());
            obj.UI.agentReport.Layout.Column = [1 2];
            spacer = uilabel(c, Text=""); spacer.Layout.Column = [1 2];
            lab = uilabel(c, Text="Claude can only use the rig's agent tools, within their limits. Amplifier changes need your OK, one by one or with the plan.", ...
                FontSize=10, FontColor=[0.45 0.45 0.45], WordWrap="on"); lab.Layout.Column = [1 2];
            r = uigridlayout(g, [5 1], RowHeight={20, 170, 28, 20, "1x"}, RowSpacing=6);
            uilabel(r, Text="Plan", FontWeight="bold");
            obj.UI.agentPlan = uitextarea(r, Value="", Editable="off", FontName="Consolas");
            p = uigridlayout(r, [1 4], ColumnWidth={90, 230, 80, "1x"}, Padding=[0 0 0 0], ColumnSpacing=6);
            obj.UI.agentApprove = uibutton(p, Text="Approve", Enable="off", ...
                ButtonPushedFcn=@(~, ~) obj.agentPlanAnswer("Approve"));
            obj.UI.agentApproveAll = uibutton(p, Text="Approve with its amplifier changes", Enable="off", ...
                Tooltip="The mode and holding changes listed in the plan then run without asking, in that order", ...
                ButtonPushedFcn=@(~, ~) obj.agentPlanAnswer("Approve with its amplifier changes"));
            obj.UI.agentRevise = uibutton(p, Text="Revise", Enable="off", ...
                ButtonPushedFcn=@(~, ~) obj.agentPlanAnswer("Revise"));
            obj.UI.agentComment = uieditfield(p, Value="", Placeholder="comment for Revise (or with Approve)");
            uilabel(r, Text="Log", FontWeight="bold");
            obj.UI.agentLog = uitextarea(r, Value="", Editable="off", FontName="Consolas", FontSize=11);
            obj.UI.agentAsked = 0;
        end

        function agentAskPushed(obj)
            goal = strjoin(string(obj.UI.agentGoal.Value), newline);
            try
                obj.runAgent(goal);
            catch e
                obj.status("Agent: " + e.message, true);
                obj.UI.agentStatus.Text = e.message;
            end
        end

        function agentPausePushed(obj)
            if ~obj.agentRunning(), return; end
            if obj.Agent.Paused, obj.Agent.resume(); else, obj.Agent.pause(); end
        end

        function agentPlanAnswer(obj, choice)
            if ~obj.agentRunning() || isempty(obj.Agent.Question) || obj.Agent.Question.kind ~= "plan", return; end
            c = string(obj.UI.agentComment.Value);
            if choice == "Revise" && strtrim(c) == ""
                obj.status("Say what to change in the comment box, then Revise.", true); return
            end
            obj.UI.agentComment.Value = "";
            obj.Agent.answer(choice, c);
        end

        function openAgentReport(obj)
            if isempty(obj.Agent) || ~isvalid(obj.Agent) || obj.Agent.ReportFile == "", return; end
            [d, n] = fileparts(obj.Agent.ReportFile);
            h = fullfile(d, n + ".html");
            if isfile(h), web(h, "-browser"); else, open(obj.Agent.ReportFile); end
        end

        function onAgent(obj, ag)
            % the agent changed: log, status, plan, questions
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            u = obj.UI;
            lines = strings(numel(ag.Log), 1);
            for k = 1:numel(ag.Log)
                e = ag.Log(k);
                lines(k) = sprintf("[%02d:%02d] %-6s %s", floor(e.time / 60), floor(mod(e.time, 60)), e.kind, e.text);
            end
            if ~isequal(string(u.agentLog.Value), lines)
                u.agentLog.Value = lines; scroll(u.agentLog, "bottom");
            end
            u.agentStatus.Text = ag.status();
            running = ag.isRunning();
            u.agentAsk.Enable = ~running; u.agentStop.Enable = running; u.agentPause.Enable = running;
            u.agentPause.Text = "Pause"; if ag.Paused, u.agentPause.Text = "Resume"; end
            set([u.agentCh, u.agentSim], Enable=~running);
            q = ag.Question;
            isPlan = ~isempty(q) && q.kind == "plan";
            set([u.agentApprove, u.agentApproveAll, u.agentRevise], Enable=isPlan);
            if isPlan, u.agentPlan.Value = q.text; end
            if ~isempty(q) && ~isPlan && obj.UI.agentAsked ~= numel(ag.Log)
                obj.UI.agentAsked = numel(ag.Log);
                ttl = "Claude asks"; if q.kind == "approval", ttl = "Approve an amplifier change?"; end
                if q.kind == "health", ttl = "Cell health"; end
                uiconfirm(obj.Figure, q.text, ttl, Options=cellstr(q.choices), DefaultOption=1, ...
                    CancelOption=numel(q.choices), CloseFcn=@(~, e) obj.agentDialogAnswer(ag, q, e.SelectedOption));
            end
            if ag.State == "done"
                u.agentReport.Enable = ag.ReportFile ~= "";
                obj.status("Agent: " + ag.StopReason, startsWith(ag.StopReason, ["error", "stopped", "no cell", "Claude declined"]));
            end
        end

        function agentDialogAnswer(~, ag, q, choice)
            if isvalid(ag) && ~isempty(ag.Question) && isequal(ag.Question, q), ag.answer(string(choice)); end
        end

        %% callbacks
        function onTab(obj, tab)
            if tab == obj.UI.recordTab && obj.Scope.IsRunning
                obj.stopScope(); obj.status("Scope stopped.");
            end
        end

        function toggleScope(obj, on)
            if on, obj.startScope(); else, obj.stopScope(); obj.status("Scope stopped."); end
        end

        function restartScope(obj)
            if obj.Scope.IsRunning, obj.startScope(); end
        end

        function setScope(obj, name, v)
            obj.Scope.(name) = v;           % pulse size and averaging apply on the next block
        end

        function toggleRecord(obj, on)
            if on, obj.startRecording(); else, obj.stopRecording(); end
        end

        function newFile(obj)
            if ~obj.Acq.IsRunning, return; end
            obj.Acq.newFile("from window");
            obj.status("New file.");
        end

        function clearTrend(obj)
            for s = obj.UI.scope, set(s.trend, XData=NaN, YData=NaN); end
            obj.UI.trendStart = obj.Scope.Blocks;
        end

        function setWindow(obj, v)
            if ~isempty(obj.Chart), obj.Chart.WindowSeconds = v; end
        end

        function setRCPeriod(obj, v)
            if ~isempty(obj.RC) && isvalid(obj.RC), obj.RC.Period = v; end
        end

        function setAutoY(obj, v)
            if ~isempty(obj.Chart), obj.Chart.AutoY = v; end
        end

        function browse(obj)
            d = uigetdir(obj.UI.saveDir.Value, "Save recordings to");
            figure(obj.Figure);
            if ischar(d), obj.UI.saveDir.Value = d; end
        end

        function setRecordControls(obj, on)
            st = matlab.lang.OnOffSwitchState(on);
            set([obj.UI.inputs, obj.UI.saveDir, obj.UI.baseName, obj.UI.extraAI, obj.UI.di, obj.UI.rate], Enable=st);
            set([obj.UI.newFile, obj.UI.markBtn], Enable=~st);
            obj.UI.scopeRun.Enable = st;
        end

        function onScope(obj, results)
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            if ~isempty(obj.LastScopeDraw) && toc(obj.LastScopeDraw) < 0.15, return; end   % <= ~7 redraws/s
            obj.LastScopeDraw = tic;
            for r = results
                j = find([obj.UI.scope.channel] == r.channel, 1);
                if isempty(j) || isempty(r.t), continue; end
                s = obj.UI.scope(j);
                set(s.trace, XData=r.t * 1e3, YData=r.y);
                if r.fitOK, set(s.fit, XData=r.fitT * 1e3, YData=r.fitY);
                else, set(s.fit, XData=NaN, YData=NaN); end
                ylabel(s.ax, string(r.units));
                s.read.Text = readout(r);
                tr = obj.Scope.Trend(find([obj.Scope.Results.channel] == r.channel, 1));
                k0 = 1;
                if isfield(obj.UI, "trendStart"), k0 = max(1, numel(tr.t) - (obj.Scope.Blocks - obj.UI.trendStart) + 1); end
                v = tr.value(k0:end) / 1e6; v(v <= 0) = NaN;
                set(s.trend, XData=tr.t(k0:end), YData=v);
                if r.mode == "IC", ylabel(s.trendAx, "Rin (MΩ)"); else, ylabel(s.trendAx, "Rt (MΩ)"); end
            end
            drawnow limitrate
        end

        function tick(obj)
            if ~isvalid(obj) || isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            if ~isempty(obj.Runner) && isvalid(obj.Runner) && obj.Runner.isRunning(), obj.onProtocol(obj.Runner); end
            a = obj.Acq;
            if a.IsRunning
                t = a.currentScanEstimate() / a.Rate;
                [~, fn, ext] = fileparts(a.CurrentFile);
                obj.UI.recInfo.Text = sprintf("REC  %02d:%02d:%04.1f", floor(t/3600), mod(floor(t/60), 60), mod(t, 60));
                obj.UI.recInfo.FontColor = [0.85 0.2 0.2];
                obj.UI.fileInfo.Text = sprintf("%s%s  (file %d)", fn, ext, a.FileIndex);
                if ~isempty(a.LastError)
                    obj.status("Acquisition error: " + a.LastError.message, true);
                end
            else
                obj.UI.recInfo.Text = "";
            end
            if obj.UI.scopeRun.Value && ~obj.Scope.IsRunning
                msg = "Scope stopped"; if ~isempty(obj.Scope.LastError), msg = msg + ": " + obj.Scope.LastError.message; end
                obj.stopScope(); obj.status(msg, true);
            elseif obj.Scope.IsRunning && ~isempty(obj.Scope.LastError)
                obj.status("Scope: " + obj.Scope.LastError.message, true);
            end
        end

        %% helpers
        function chans = scopeChannels(obj)
            chans = find([obj.UI.scopeCh.Value]);
        end

        function [ais, names] = recordInputs(obj)
            on = [obj.UI.inputs.Value];
            ais = [obj.Wiring(on).ai];
            names = string({obj.Wiring(on).name});
            extra = str2num(obj.UI.extraAI.Value); %#ok<ST2NM> numbers only
            extra = setdiff(extra(:)', ais, "stable");
            ais = [ais extra];
            names = [names "ai" + string(extra)];
        end

        function status(obj, msg, isError)
            if nargin < 3, isError = false; end
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            obj.UI.status.Text = msg;
            if isError, obj.UI.status.FontColor = [0.8 0.1 0.1]; else, obj.UI.status.FontColor = [0.3 0.3 0.3]; end
        end
    end
end

function s = readout(r)
if r.mode == "I=0"
    s = sprintf("I=0   Vm %s", si(r.baseline, "V")); return
end
if r.mode == "IC"
    s = sprintf("Rin %s   tau %s   Cm %s\nVrest %s   step %s   n=%d", si(r.Rt, "Ω"), si(r.tau, "s"), ...
        si(r.Cm, "F"), si(r.baseline, "V"), si(r.step, "A"), r.nAveraged);
    return
end
if r.fitOK
    s = sprintf("Rt %s   Rs %s   Rm %s   Cm %s\nIhold %s   tau %s   step %s   n=%d", si(r.Rt, "Ω"), si(r.Rs, "Ω"), ...
        si(r.Rm, "Ω"), si(r.Cm, "F"), si(r.baseline, "A"), si(r.tau, "s"), si(r.step, "V"), r.nAveraged);
else
    s = sprintf("Rt %s\nIhold %s   step %s   n=%d", si(r.Rt, "Ω"), si(r.baseline, "A"), si(r.step, "V"), r.nAveraged);
end
end

function s = si(v, u)
% Engineering notation: 512e6 -> "512 MΩ"
if ~isfinite(v), s = "--"; return; end
p = ["p", "n", "µ", "m", "", "k", "M", "G", "T"];
e = floor(log10(abs(v)) / 3);
if v == 0, e = 0; end
e = max(-4, min(4, e));
x = v / 10^(3 * e);
if abs(x) >= 100, f = "%.0f"; elseif abs(x) >= 10, f = "%.1f"; else, f = "%.2f"; end
s = sprintf(f + " %s%s", x, p(e + 5), u);
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

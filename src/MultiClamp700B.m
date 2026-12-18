classdef MultiClamp700B < handle
    %MULTICLAMP700B Control and read a MultiClamp 700B through MultiClamp Commander.
    %
    %   Requires MultiClamp 700B Commander to be running. Talks to it through
    %   Molecular Devices' AxMultiClampMsg.dll via a small .NET bridge
    %   (src/dotnet/MultiClampMsg.cs), compiled on first use with the C#
    %   compiler that ships with Windows. No MATLAB C compiler is required.
    %
    %   mc = MultiClamp700B();                       % rig amplifier from rigConfig
    %   mc.setMode("VC");
    %   mc.set("Holding", -0.070); mc.set("HoldingEnable", true);
    %   mc.run("AutoFastComp");
    %   mc.setPrimarySignal("Im");  mc.set("PrimarySignalLPF", 2000);
    %   s = mc.getAll();  ...  mc.restore(s);        % snapshot and put back
    %   mc.list()                                    % every setting with units
    %
    %   Settings use SI units as the SDK does: volts, amps, ohms, farads,
    %   seconds, hertz; RsCompCorrection/Prediction in percent. Holding,
    %   TestSignalAmplitude and PulseAmplitude are volts in VC, amps in IC.
    %   Commander keeps separate values per mode; get/set act on the current mode.
    %
    %   Every change made through this object (set, setMode, run, restore,
    %   quickSelect) fires the SettingsChanged event, so a recording
    %   (EPAcquisition) can note it at once; changes made in Commander are
    %   found by polling recordingState()/getAll().

    properties (Constant)
        Modes = ["VC", "IC", "I=0"]           % MCCMSG_MODE_VCLAMP=0, ICLAMP=1, ICLAMPZERO=2

        % name, type, units, mode it belongs to ("" = all modes)
        Settings = cell2table({ ...
            "Holding",                   "double", "V|A",   ""
            "HoldingEnable",             "bool",   "",      ""
            "ModeSwitchEnable",          "bool",   "",      ""
            "TestSignalEnable",          "bool",   "",      ""
            "TestSignalAmplitude",       "double", "V|A",   ""
            "TestSignalFrequency",       "double", "Hz",    ""
            "PipetteOffset",             "double", "V",     ""
            "SlowCurrentInjEnable",      "bool",   "",      "IC"
            "SlowCurrentInjLevel",       "double", "V",     "IC"
            "SlowCurrentInjSettlingTime","double", "s",     "IC"
            "FastCompCap",               "double", "F",     "VC"
            "FastCompTau",               "double", "s",     "VC"
            "SlowCompCap",               "double", "F",     "VC"
            "SlowCompTau",               "double", "s",     "VC"
            "SlowCompTauX20Enable",      "bool",   "",      "VC"
            "NeutralizationEnable",      "bool",   "",      "IC"
            "NeutralizationCap",         "double", "F",     "IC"
            "WholeCellCompEnable",       "bool",   "",      "VC"
            "WholeCellCompCap",          "double", "F",     "VC"
            "WholeCellCompResist",       "double", "Ohm",   "VC"
            "RsCompEnable",              "bool",   "",      "VC"
            "RsCompBandwidth",           "double", "Hz",    "VC"
            "RsCompCorrection",          "double", "%",     "VC"
            "RsCompPrediction",          "double", "%",     "VC"
            "OscKillerEnable",           "bool",   "",      ""
            "PrimarySignal",             "uint",   "",      ""
            "PrimarySignalGain",         "double", "",      ""
            "PrimarySignalLPF",          "double", "Hz",    ""
            "PrimarySignalHPF",          "double", "Hz",    ""
            "ScopeSignalLPF",            "double", "Hz",    ""
            "SecondarySignal",           "uint",   "",      ""
            "SecondarySignalGain",       "double", "",      ""
            "SecondarySignalLPF",        "double", "Hz",    ""      % 700B: 10 kHz or 100 kHz (bypass) only
            "OutputZeroEnable",          "bool",   "",      ""
            "OutputZeroAmplitude",       "double", "V",     ""
            "LeakSubEnable",             "bool",   "",      "VC"
            "LeakSubResist",             "double", "Ohm",   "VC"
            "BridgeBalEnable",           "bool",   "",      "IC"
            "BridgeBalResist",           "double", "Ohm",   "IC"
            "PulseAmplitude",            "double", "V|A",   ""
            "PulseDuration",             "double", "s",     ""
            "ZapDuration",               "double", "s",     ""
            "BuzzDuration",              "double", "s",     ""
            "MeterResistEnable",         "bool",   "",      ""
            "MeterIrmsEnable",           "bool",   "",      ""
            }, VariableNames=["name", "type", "units", "mode"])

        % Actions callable with run(); Reset restores Commander defaults.
        Actions = ["AutoPipetteOffset", "AutoFastComp", "AutoSlowComp", "AutoWholeCellComp", ...
            "AutoOutputZero", "AutoLeakSub", "AutoBridgeBal", "ClearPlus", "ClearMinus", ...
            "Pulse", "Zap", "Buzz", "Reset", "ToggleAlwaysOnTop", "ToggleResize"]

        % Output signal ids from AxMultiClampMsg.h, by mode.
        PrimaryVC   = dictionary(["Im","Vm","Vp","100xVm","ExtCmd","Aux1","Aux2"], uint32(0:6))
        PrimaryIC   = dictionary(["Vm","Im","Icmd","100xVm","ExtCmd","Aux1","Aux2"], uint32(7:13))
        SecondaryVC = dictionary(["Im","Vm","Vp","100xVm","ExtCmd","Aux1","Aux2"], uint32(0:6))
        SecondaryIC = dictionary(["Vm","Im","Icmd","Vp","100xVm","ExtCmd","Aux1","Aux2"], uint32(7:14))

        % Feedback resistor selector -> ohms (700B). VC index 1 = 500 MOhm verified on the rig.
        FeedbackOhms = [50e6 500e6 5e9]

        % Values the 700B accepts (others snap to the nearest; read back on the rig 2026-12-11).
        PrimaryGains   = [1 2 5 10 20 50 100 200 500 1000 2000]
        SecondaryGains = [1 2 5 10 20 50 100]
        PrimaryLPFs    = [100 200 300 400 600 800 1000 1600 2000 3000 4000 6000 8000 10000 16000 20000 30000 100000]  % 100 kHz = bypass
        PrimaryHPFs    = [0 0.1 1 3 10 30 100 300]       % 0 = DC
        SecondaryLPFs  = [10000 100000]                  % 100 kHz = bypass

        % Settings that change what a recorded output means (signal, scale or
        % filtering). A change in any of them starts a new data file.
        RecordingSettings = ["PrimarySignal", "PrimarySignalGain", "PrimarySignalLPF", ...
            "PrimarySignalHPF", "SecondarySignal", "SecondarySignalGain", "SecondarySignalLPF"]
    end

    events
        SettingsChanged     % fired after any change made through this object
    end

    properties (SetAccess = private)
        SerialNumber (1,1) string = ""
        Channel (1,1) double = 1
        TimeoutMs (1,1) double = 3000
    end

    properties (Access = private)
        Net = []
        Quiet = 0           % >0 while a multi-step change is in progress (one notify at the end)
    end

    methods
        function obj = MultiClamp700B(opts)
            arguments
                opts.Channel (1,1) double {mustBeMember(opts.Channel, [1 2])} = rigConfig().ampChannel
                opts.SerialNumber (1,1) string = rigConfig().ampSerial   % "" = first 700B found
                opts.SdkFolder (1,1) string = MultiClamp700B.defaultSdkFolder()
                opts.TimeoutMs (1,1) double = 3000
            end
            MultiClamp700B.loadBridge();
            dll = fullfile(opts.SdkFolder, "AxMultiClampMsg.dll");
            if ~isfile(dll)
                error("MultiClamp700B:sdk", ...
                    "%s not found. Install MultiClamp 700B Commander or pass SdkFolder=.", dll);
            end
            obj.TimeoutMs = opts.TimeoutMs;
            obj.Net = obj.net(@() Sabalab.MultiClampMsg(char(dll), uint32(opts.TimeoutMs)));
            obj.net(@() obj.Net.Select(uint32(opts.Channel), char(opts.SerialNumber)));
            obj.SerialNumber = string(obj.Net.Serial);
            obj.Channel = double(obj.Net.Channel);
            try
                Sabalab.MultiClampTelegraph.Open(char(obj.SerialNumber), uint32(obj.Channel));
            catch e
                warning("MultiClamp700B:telegraph", "Telegraph subscription failed: %s", e.message);
            end
        end

        %% generic access
        function v = get(obj, name)
            %GET Read a setting by name (see list()).
            row = obj.setting(name);
            switch row.type
                case "double", v = obj.net(@() obj.Net.GetDouble(char(row.name)));
                case "bool",   v = logical(obj.net(@() obj.Net.GetBool(char(row.name))));
                case "uint",   v = double(obj.net(@() obj.Net.GetUInt(char(row.name))));
            end
        end

        function set(obj, name, value)
            %SET Write a setting by name. Values in SI units (see list()).
            row = obj.setting(name);
            if row.name == "TestSignalFrequency"
                % SDK quirk (verified on the rig): MCCMSG_SetTestSignalFrequency takes the
                % PERIOD in seconds while the getter returns hertz. Callers always use hertz.
                value = 1 / value;
            end
            switch row.type
                case "double", obj.net(@() obj.Net.SetDouble(char(row.name), double(value)));
                case "bool",   obj.net(@() obj.Net.SetBool(char(row.name), logical(value)));
                case "uint",   obj.net(@() obj.Net.SetUInt(char(row.name), uint32(value)));
            end
            obj.changed();
        end

        function run(obj, action)
            %RUN Trigger an action, e.g. "AutoFastComp", "AutoPipetteOffset", "Zap".
            action = string(action);
            if ~any(obj.Actions == action)
                error("MultiClamp700B:action", "Unknown action %s. Valid: %s", action, strjoin(obj.Actions, ", "));
            end
            if startsWith(action, "Auto")
                % auto functions measure and iterate; they can outlast the normal timeout
                obj.net(@() obj.Net.SetUInt('TimeOut', uint32(15000)));
                c = onCleanup(@() obj.net(@() obj.Net.SetUInt('TimeOut', uint32(obj.TimeoutMs))));
            end
            obj.net(@() obj.Net.Run(char(action)));
            obj.changed();
        end

        function quickSelect(obj, button)
            %QUICKSELECT Press Commander quick-select button 1, 2 or 3.
            obj.net(@() obj.Net.QuickSelectButton(uint32(button - 1)));
            obj.changed();
        end

        function s = getAll(obj)
            %GETALL Snapshot of every setting that applies in the current mode.
            s = struct();
            s.mode = obj.getMode();
            for k = 1:height(obj.Settings)
                r = obj.Settings(k, :);
                if r.mode ~= "" && r.mode ~= s.mode, continue; end
                try
                    s.(r.name) = obj.get(r.name);
                catch
                    % not available on this hardware/mode
                end
            end
        end

        function restore(obj, s)
            %RESTORE Put back a getAll() snapshot (switches to its mode first).
            %   Only settings that differ are written; enables are written last so
            %   compensation values are in place before they are switched on.
            obj.Quiet = obj.Quiet + 1;
            c = onCleanup(@() obj.endQuiet());
            if obj.getMode() ~= s.mode, obj.setMode(s.mode); end
            names = string(fieldnames(s))';
            names(names == "mode") = [];
            isEnable = endsWith(names, "Enable");
            for n = [names(~isEnable) names(isEnable)]
                try
                    if ~isequal(obj.get(n), s.(n)), obj.set(n, s.(n)); end
                catch e
                    warning("MultiClamp700B:restore", "Could not restore %s: %s", n, e.message);
                end
            end
        end

        function t = list(obj)
            %LIST Table of every setting, its units and current value (current mode).
            t = obj.Settings;
            mode = obj.getMode();
            t.value = strings(height(t), 1);
            for k = 1:height(t)
                if t.mode(k) ~= "" && t.mode(k) ~= mode, t.value(k) = "(" + t.mode(k) + " only)"; continue; end
                try
                    t.value(k) = string(obj.get(t.name(k)));
                catch e
                    t.value(k) = "n/a";
                end
            end
            u = t.units;
            u(u == "V|A") = ifelse(mode == "VC", "V", "A");
            t.units = u;
        end

        %% mode and signals
        function setMode(obj, mode)
            k = find(obj.Modes == upper(string(mode)), 1);
            if isempty(k), error("MultiClamp700B:mode", "Mode must be VC, IC or I=0."); end
            obj.net(@() obj.Net.SetUInt('Mode', uint32(k - 1)));
            obj.changed();
        end

        function m = getMode(obj)
            m = obj.Modes(double(obj.net(@() obj.Net.GetUInt('Mode'))) + 1);
        end

        function setPrimarySignal(obj, name)
            %SETPRIMARYSIGNAL "Im", "Vm", "Vp", "100xVm", "Icmd", "ExtCmd", "Aux1", "Aux2" (per mode).
            d = obj.signalMap("Primary");
            obj.set("PrimarySignal", d(string(name)));
        end
        function name = getPrimarySignal(obj)
            name = obj.signalName("Primary", obj.get("PrimarySignal"));
        end
        function setSecondarySignal(obj, name)
            d = obj.signalMap("Secondary");
            obj.set("SecondarySignal", d(string(name)));
        end
        function name = getSecondarySignal(obj)
            name = obj.signalName("Secondary", obj.get("SecondarySignal"));
        end

        function r = getFeedbackResistor(obj, mode)
            %GETFEEDBACKRESISTOR Feedback resistor in ohms for "VC" or "IC" (default: current mode).
            arguments
                obj
                mode (1,1) string = obj.getMode()
            end
            idx = double(obj.net(@() obj.Net.GetFeedbackResistor(mode == "VC")));
            if idx >= numel(obj.FeedbackOhms), error("MultiClamp700B:rf", "Unknown feedback resistor index %d.", idx); end
            r = obj.FeedbackOhms(idx + 1);
        end

        function sc = outputScale(obj, which)
            %OUTPUTSCALE Conversion of the "Primary" or "Secondary" output voltage to units.
            %   sc.scale (units per volt at the AI), sc.units, sc.signal.
            %   Verified on the rig against injected steps (model cell, 2026-12-11),
            %   all multiplied by the output's gain:
            %     Primary   VC Im              Rf V/A   -> pA
            %     Secondary VC Im, IC Im       Rf V/A   -> pA
            %     Vm (either output, VC/IC)    10 V/V   -> mV
            %     Secondary Vp (VC/IC)         1 V/V    -> mV
            %   In IC the primary current signals ("Im", "Icmd") did not reliably
            %   follow injected holding current, so they and any signal not listed
            %   are left unscaled (1, "V"). Record IC current on the secondary.
            arguments
                obj
                which (1,1) string {mustBeMember(which, ["Primary", "Secondary"])}
            end
            mode = obj.getMode();
            if which == "Primary", sig = obj.getPrimarySignal(); else, sig = obj.getSecondarySignal(); end
            g = obj.get(which + "SignalGain");
            isCurrent = sig == "Im" && (mode == "VC" || which == "Secondary");
            if isCurrent
                rf = obj.getFeedbackResistor(ifelse(mode == "VC", "VC", "IC"));
                s = 1e12 / (rf * g); u = "pA";
            elseif sig == "Vm"
                s = 1e3 / (10 * g); u = "mV";
            elseif sig == "Vp" && which == "Secondary"
                s = 1e3 / g; u = "mV";
            else
                s = 1; u = "V";
            end
            sc = struct("scale", s, "units", u, "signal", sig);
        end

        function [sc, key] = outputScales(obj)
            %OUTPUTSCALES Both outputs' scales, plus a key that changes whenever either does.
            sc.primary = obj.outputScale("Primary");
            sc.secondary = obj.outputScale("Secondary");
            key = sprintf("%s|P:%s %g %s|S:%s %g %s", obj.getMode(), ...
                sc.primary.signal, sc.primary.scale, sc.primary.units, ...
                sc.secondary.signal, sc.secondary.scale, sc.secondary.units);
        end

        function [unitsPerVolt, units, key] = primaryScale(obj)
            %PRIMARYSCALE Primary output scale (kept for existing callers; see outputScale).
            sc = obj.outputScale("Primary");
            unitsPerVolt = sc.scale; units = sc.units;
            key = sprintf("%s|%s|%g", obj.getMode(), sc.signal, sc.scale);
        end

        function st = recordingState(obj)
            %RECORDINGSTATE Mode, output signals, gains, filters and feedback resistor.
            %   Cheap (about 2 ms); a change in any field means recorded data
            %   from this amplifier has a new meaning, scale or filtering.
            st.mode = obj.getMode();
            for n = obj.RecordingSettings
                st.(n) = obj.get(n);
            end
            try
                st.feedbackOhms = obj.getFeedbackResistor(ifelse(st.mode == "VC", "VC", "IC"));
            catch
                st.feedbackOhms = NaN;
            end
        end

        function n = telegraphCount(obj)
            %TELEGRAPHCOUNT Distinct telegraph states received from Commander for this channel.
            %   The listener asks Commander for every subscribed channel's packet
            %   every 250 ms (Commander does not always push changes) and counts a
            %   packet only when its contents differ. A packet carries mode, an output's signal, gain or
            %   low-pass, whole-cell compensation or the external command
            %   sensitivity changes, so a new count means the recording state
            %   changed. Reading it costs nothing and needs no channel selection.
            n = double(Sabalab.MultiClampTelegraph.Count(char(obj.SerialNumber), uint32(obj.Channel)));
        end

        function t = telegraph(obj)
            %TELEGRAPH Latest telegraph from Commander for this channel ([] if none yet).
            %   Fields: mode, primary/secondary signal id, gain, scale (output V
            %   per unit, before gain) and its units, lowPass; membraneCap and
            %   seriesResistance (whole-cell compensation, 0 when off);
            %   extCmdSensitivity (V/V in VC, A/V in IC, 0 in I=0).
            b = uint8(Sabalab.MultiClampTelegraph.Packet(char(obj.SerialNumber), uint32(obj.Channel)));
            t = [];
            if numel(b) < 188, return; end
            u = @(o) double(typecast(b(o+1:o+4), 'uint32'));
            d = @(o) typecast(b(o+1:o+8), 'double');
            units = ["V/V", "V/mV", "V/uV", "V/A", "V/mA", "V/uA", "V/nA", "V/pA"];
            un = @(k) units(min(k, numel(units) - 1) + 1);
            t.count = obj.telegraphCount();
            t.mode = obj.Modes(min(u(20), 2) + 1);
            t.primarySignalId = u(24);   t.primaryGain = d(28);
            t.primaryScale = d(36);      t.primaryScaleUnits = un(u(44));
            t.primaryLowPass = d(48);
            t.membraneCap = d(56);
            t.extCmdSensitivity = d(64);
            t.secondarySignalId = u(72); t.secondaryScale = d(76);
            t.secondaryScaleUnits = un(u(84));
            t.secondaryGain = d(92);     t.secondaryLowPass = d(100);
            t.seriesResistance = d(172);
            t.commanderVersion = string(deblank(char(b(109:124))));
        end

        function tf = isSelected(obj)
            %ISSELECTED True if this channel is the SDK's current selection.
            %   The SDK addresses one channel per process at a time, and switching
            %   (about 60 ms) also switches Commander's visible tab.
            tf = logical(obj.Net.IsSelected);
        end

        function v = getMeter(obj, k)
            %GETMETER This channel's Commander meter in SI units: k = 1 Vm (V), 2 Im (A).
            %   The SDK's four meters are shared by both channels (ch1 V, ch1 I,
            %   ch2 V, ch2 I; checked against Commander's display 2026-12-11).
            arguments
                obj
                k (1,1) double {mustBeMember(k, [1 2])}
            end
            v = obj.net(@() obj.Net.GetMeterValue(uint32(2 * (obj.Channel - 1) + k - 1)));
        end

        %% convenience wrappers kept for readability
        function setHolding(obj, v),        obj.set("Holding", v); end
        function v = getHolding(obj),       v = obj.get("Holding"); end
        function setHoldingEnable(obj, tf), obj.set("HoldingEnable", tf); end
        function tf = getHoldingEnable(obj),tf = obj.get("HoldingEnable"); end
        function setPrimaryGain(obj, g),    obj.set("PrimarySignalGain", g); end
        function g = getPrimaryGain(obj),   g = obj.get("PrimarySignalGain"); end
        function setPrimaryLPF(obj, hz),    obj.set("PrimarySignalLPF", hz); end
        function hz = getPrimaryLPF(obj),   hz = obj.get("PrimarySignalLPF"); end
        function g = getSecondaryGain(obj), g = obj.get("SecondarySignalGain"); end

        function s = getState(obj)
            %GETSTATE Settings snapshot stored with each data file.
            s = obj.getAll();
            s.model = "MultiClamp 700B";
            s.serial = obj.SerialNumber;
            s.channel = obj.Channel;
            s.time = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS"));
            s.primarySignalName = obj.getPrimarySignal();
            s.secondarySignalName = obj.getSecondarySignal();
            try, s.feedbackOhms = obj.getFeedbackResistor(); catch, end
            try
                t = obj.telegraph();
                if ~isempty(t)
                    s.extCmdSensitivity = t.extCmdSensitivity;   % V/V (VC) or A/V (IC); not readable via the SDK
                    s.telegraph = t;
                end
            catch
            end
        end

        function delete(obj)
            if ~isempty(obj.Net)
                try, obj.Net.Dispose(); catch, end
            end
        end
    end

    methods (Static)
        function f = defaultSdkFolder()
            f = "C:\Program Files\Molecular Devices\MultiClamp 700B Commander\3rd Party Support\AxMultiClampMsg";
        end

        function list = listAmplifiers(sdkFolder)
            %LISTAMPLIFIERS Table of every amplifier Commander can see.
            arguments
                sdkFolder (1,1) string = MultiClamp700B.defaultSdkFolder()
            end
            MultiClamp700B.loadBridge();
            n = Sabalab.MultiClampMsg(char(fullfile(sdkFolder, "AxMultiClampMsg.dll")), uint32(3000));
            c = onCleanup(@() n.Dispose());
            s = string(n.List());
            f = split(s(:), "|", 2);
            if isempty(s), f = strings(0, 5); end
            list = table(double(f(:,1)), f(:,2), double(f(:,3)), double(f(:,4)), double(f(:,5)), ...
                VariableNames=["model","serial","com","device","channel"]);
        end
    end

    methods (Static, Access = private)
        function loadBridge()
            persistent loaded
            if ~isempty(loaded), return; end
            here = fileparts(mfilename("fullpath"));
            src = fullfile(here, "dotnet", ["MultiClampMsg.cs", "MultiClampTelegraph.cs"]);
            out = fullfile(here, "..", "build", "SabalabMultiClamp.dll");
            o = dir(out);
            newest = max(arrayfun(@(f) dir(f).datenum, src));
            if isempty(o) || o.datenum < newest
                if ~isfolder(fileparts(out)), mkdir(fileparts(out)); end
                csc = fullfile(getenv("WINDIR"), "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe");
                [status, msg] = system(sprintf('"%s" /nologo /target:library /platform:x64 /r:System.Windows.Forms.dll /out:"%s" %s', ...
                    csc, out, strjoin('"' + src + '"', " ")));
                if status ~= 0, error("MultiClamp700B:build", "Building the .NET bridge failed:\n%s", msg); end
            end
            NET.addAssembly(char(java.io.File(out).getCanonicalPath()));
            loaded = true;
        end
    end

    methods (Access = private)
        function changed(obj)
            if obj.Quiet == 0, notify(obj, "SettingsChanged"); end
        end

        function endQuiet(obj)
            obj.Quiet = max(0, obj.Quiet - 1);
            obj.changed();
        end

        function row = setting(obj, name)
            row = obj.Settings(obj.Settings.name == string(name), :);
            if isempty(row)
                error("MultiClamp700B:setting", "Unknown setting %s. See mc.list().", name);
            end
        end

        function d = signalMap(obj, which)
            if obj.getMode() == "VC", d = obj.(which + "VC"); else, d = obj.(which + "IC"); end
        end

        function name = signalName(obj, which, id)
            for mode = ["VC", "IC"]
                d = obj.(which + mode);
                k = find(values(d) == id, 1);
                if ~isempty(k), n = keys(d); name = n(k); return; end
            end
            name = "id" + id;
        end

        function varargout = net(~, f)
            % Run a bridge call and turn .NET exceptions into readable MATLAB errors.
            try
                [varargout{1:nargout}] = f();
            catch e
                if isa(e, "NET.NetException")
                    inner = e.ExceptionObject;
                    while ~isempty(inner.InnerException), inner = inner.InnerException; end
                    error("MultiClamp700B:sdk", "%s", char(inner.Message));
                end
                rethrow(e);
            end
        end
    end
end

function v = ifelse(c, a, b)
    if c, v = a; else, v = b; end
end

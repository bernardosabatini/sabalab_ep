classdef MultiClamp700B < handle
    %MULTICLAMP700B Control and read a MultiClamp 700B through MultiClamp Commander.
    %
    %   Requires MultiClamp 700B Commander to be running. Talks to it through
    %   Molecular Devices' AxMultiClampMsg.dll via a small .NET bridge
    %   (src/dotnet/MultiClampMsg.cs), which is compiled with the C# compiler
    %   that ships with Windows the first time it is needed. No MATLAB C
    %   compiler is required.
    %
    %   mc = MultiClamp700B();                 % channel 1 of the first 700B found
    %   mc = MultiClamp700B(Channel=2);
    %   mc.setMode("VC");  mc.setHolding(-0.070);  mc.setHoldingEnable(true);
    %   s = mc.getState();                     % struct, stored by EPAcquisition
    %   acq.Amplifier = mc;
    %
    %   Units follow the SDK: holding is volts in VC and amps in IC.

    properties (Constant)
        Modes = ["VC", "IC", "I=0"]           % MCCMSG_MODE_VCLAMP=0, ICLAMP=1, ICLAMPZERO=2
    end

    properties (SetAccess = private)
        SerialNumber (1,1) string = ""
        Channel (1,1) double = 1
    end

    properties (Access = private)
        Net = []
    end

    methods
        function obj = MultiClamp700B(opts)
            arguments
                opts.Channel (1,1) double {mustBeMember(opts.Channel, [1 2])} = 1
                opts.SerialNumber (1,1) string = ""     % "" = first 700B found
                opts.SdkFolder (1,1) string = MultiClamp700B.defaultSdkFolder()
                opts.TimeoutMs (1,1) double = 3000
            end
            MultiClamp700B.loadBridge();
            dll = fullfile(opts.SdkFolder, "AxMultiClampMsg.dll");
            if ~isfile(dll)
                error("MultiClamp700B:sdk", ...
                    "%s not found. Install MultiClamp 700B Commander or pass SdkFolder=.", dll);
            end
            obj.Net = obj.net(@() Sabalab.MultiClampMsg(char(dll), uint32(opts.TimeoutMs)));
            obj.net(@() obj.Net.Select(uint32(opts.Channel), char(opts.SerialNumber)));
            obj.SerialNumber = string(obj.Net.Serial);
            obj.Channel = double(obj.Net.Channel);
        end

        function setMode(obj, mode)
            k = find(obj.Modes == upper(string(mode)), 1);
            if isempty(k), error("MultiClamp700B:mode", "Mode must be VC, IC or I=0."); end
            obj.net(@() obj.Net.SetMode(uint32(k - 1)));
        end

        function m = getMode(obj)
            m = obj.Modes(double(obj.net(@() obj.Net.GetMode())) + 1);
        end

        function setHolding(obj, value),       obj.net(@() obj.Net.SetHolding(double(value))); end
        function v = getHolding(obj),          v = obj.net(@() obj.Net.GetHolding()); end
        function setHoldingEnable(obj, tf),    obj.net(@() obj.Net.SetHoldingEnable(logical(tf))); end
        function tf = getHoldingEnable(obj),   tf = logical(obj.net(@() obj.Net.GetHoldingEnable())); end
        function setPrimaryGain(obj, g),       obj.net(@() obj.Net.SetPrimarySignalGain(double(g))); end
        function g = getPrimaryGain(obj),      g = obj.net(@() obj.Net.GetPrimarySignalGain()); end
        function setPrimaryLPF(obj, hz),       obj.net(@() obj.Net.SetPrimarySignalLPF(double(hz))); end
        function hz = getPrimaryLPF(obj),      hz = obj.net(@() obj.Net.GetPrimarySignalLPF()); end
        function s = getPrimarySignal(obj),    s = double(obj.net(@() obj.Net.GetPrimarySignal())); end
        function s = getSecondarySignal(obj),  s = double(obj.net(@() obj.Net.GetSecondarySignal())); end
        function g = getSecondaryGain(obj),    g = obj.net(@() obj.Net.GetSecondarySignalGain()); end

        function r = getFeedbackResistor(obj, mode)
            %GETFEEDBACKRESISTOR Feedback resistor in ohms for "VC" or "IC" (default: current mode).
            arguments
                obj
                mode (1,1) string = obj.getMode()
            end
            r = double(obj.net(@() obj.Net.GetFeedbackResistor(mode == "VC")));
        end
        function v = getMeter(obj, k),         v = obj.net(@() obj.Net.GetMeterValue(uint32(k - 1))); end

        function autoPipetteOffset(obj),       obj.net(@() obj.Net.AutoPipetteOffset()); end
        function autoFastComp(obj),            obj.net(@() obj.Net.AutoFastComp()); end
        function autoSlowComp(obj),            obj.net(@() obj.Net.AutoSlowComp()); end

        function s = getState(obj)
            %GETSTATE Snapshot of the settings that matter for interpreting data.
            s.model = "MultiClamp 700B";
            s.serial = obj.SerialNumber;
            s.channel = obj.Channel;
            s.time = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS"));
            s.mode = obj.getMode();
            s.holding = obj.getHolding();
            if s.mode == "VC", s.holdingUnits = "V"; else, s.holdingUnits = "A"; end
            s.holdingEnabled = obj.getHoldingEnable();
            s.primarySignal = obj.getPrimarySignal();
            s.primaryGain = obj.getPrimaryGain();
            s.primaryLPF_Hz = obj.getPrimaryLPF();
            s.secondarySignal = obj.getSecondarySignal();
            s.secondaryGain = obj.getSecondaryGain();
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
            %LISTAMPLIFIERS Table of every amplifier channel Commander can see.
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
            src = fullfile(here, "dotnet", "MultiClampMsg.cs");
            out = fullfile(here, "..", "build", "SabalabMultiClamp.dll");
            s = dir(src); o = dir(out);
            if isempty(o) || o.datenum < s.datenum
                if ~isfolder(fileparts(out)), mkdir(fileparts(out)); end
                csc = fullfile(getenv("WINDIR"), "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe");
                [status, msg] = system(sprintf('"%s" /nologo /target:library /platform:x64 /out:"%s" "%s"', csc, out, src));
                if status ~= 0, error("MultiClamp700B:build", "Building the .NET bridge failed:\n%s", msg); end
            end
            NET.addAssembly(char(java.io.File(out).getCanonicalPath()));
            loaded = true;
        end
    end

    methods (Access = private)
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

classdef MultiClamp700B < handle
    %MULTICLAMP700B Control and read a MultiClamp 700B through MultiClamp Commander.
    %
    %   UNTESTED: written against the Molecular Devices AxMultiClampMsg SDK
    %   (MultiClamp 700B Commander 2.2+, 64-bit) before Commander was
    %   installed on the rig PC. Expect to adjust it on first use.
    %
    %   Requires MultiClamp 700B Commander to be running. MATLAB talks to it
    %   through AxMultiClampMsg.dll, which ships with Commander under
    %   ...\MultiClamp 700B Commander\3rd Party Support\AxMultiClampMsg\.
    %
    %   mc = MultiClamp700B();                 % first amplifier channel found
    %   mc = MultiClamp700B(Channel=2);        % channel 2 of the first 700B
    %   mc.setMode("VC");  mc.setHolding(-0.070);  mc.setHoldingEnable(true);
    %   s = mc.getState();                     % struct, stored by EPAcquisition
    %   acq.Amplifier = mc;
    %
    %   Units follow the SDK: holding is volts in VC and amps in IC.

    properties (Constant)
        Lib = "AxMultiClampMsg"
        Modes = ["VC", "IC", "I=0"]           % MCCMSG_MODE_VCLAMP=0, ICLAMP=1, ICLAMPZERO=2
        HwType700B = 1                         % MCCMSG_HW_TYPE_MC700B
    end

    properties (SetAccess = private)
        SerialNumber (1,1) string = ""
        Channel (1,1) double = 1
        Handle = []
    end

    methods
        function obj = MultiClamp700B(opts)
            arguments
                opts.Channel (1,1) double {mustBeMember(opts.Channel, [1 2])} = 1
                opts.SerialNumber (1,1) string = ""     % "" = first 700B found
                opts.SdkFolder (1,1) string = MultiClamp700B.defaultSdkFolder()
                opts.TimeoutMs (1,1) double = 3000
            end
            obj.load(opts.SdkFolder);
            err = libpointer("int32Ptr", 0);
            obj.Handle = calllib(obj.Lib, "MCCMSG_CreateObject", err);
            obj.check(err, "CreateObject");
            calllib(obj.Lib, "MCCMSG_SetTimeOut", obj.Handle, uint32(opts.TimeoutMs), err);
            obj.check(err, "SetTimeOut");
            obj.select(opts.Channel, opts.SerialNumber);
        end

        function setMode(obj, mode)
            k = find(obj.Modes == upper(string(mode)), 1);
            if isempty(k), error("MultiClamp700B:mode", "Mode must be VC, IC or I=0."); end
            obj.call("MCCMSG_SetMode", uint32(k - 1));
        end

        function m = getMode(obj)
            v = obj.callOut("MCCMSG_GetMode", "uint32Ptr");
            m = obj.Modes(v + 1);
        end

        function setHolding(obj, value),       obj.call("MCCMSG_SetHolding", double(value)); end
        function v = getHolding(obj),          v = obj.callOut("MCCMSG_GetHolding", "doublePtr"); end
        function setHoldingEnable(obj, tf),    obj.call("MCCMSG_SetHoldingEnable", int32(logical(tf))); end
        function tf = getHoldingEnable(obj),   tf = logical(obj.callOut("MCCMSG_GetHoldingEnable", "int32Ptr")); end
        function setPrimaryGain(obj, g),       obj.call("MCCMSG_SetPrimarySignalGain", double(g)); end
        function g = getPrimaryGain(obj),      g = obj.callOut("MCCMSG_GetPrimarySignalGain", "doublePtr"); end
        function setPrimaryLPF(obj, hz),       obj.call("MCCMSG_SetPrimarySignalLPF", double(hz)); end
        function hz = getPrimaryLPF(obj),      hz = obj.callOut("MCCMSG_GetPrimarySignalLPF", "doublePtr"); end
        function s = getPrimarySignal(obj),    s = obj.callOut("MCCMSG_GetPrimarySignal", "uint32Ptr"); end
        function s = getSecondarySignal(obj),  s = obj.callOut("MCCMSG_GetSecondarySignal", "uint32Ptr"); end
        function g = getSecondaryGain(obj),    g = obj.callOut("MCCMSG_GetSecondarySignalGain", "doublePtr"); end

        function autoPipetteOffset(obj),       obj.call("MCCMSG_AutoPipetteOffset"); end
        function autoFastComp(obj),            obj.call("MCCMSG_AutoFastComp"); end
        function autoSlowComp(obj),            obj.call("MCCMSG_AutoSlowComp"); end

        function s = getState(obj)
            %GETSTATE Snapshot of the settings that matter for interpreting data.
            s.model = "MultiClamp 700B";
            s.serial = obj.SerialNumber;
            s.channel = obj.Channel;
            s.time = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS"));
            s.mode = obj.getMode();
            s.holding = obj.getHolding();
            s.holdingUnits = ifelse(s.mode == "VC", "V", "A");
            s.holdingEnabled = obj.getHoldingEnable();
            s.primarySignal = obj.getPrimarySignal();
            s.primaryGain = obj.getPrimaryGain();
            s.primaryLPF_Hz = obj.getPrimaryLPF();
            s.secondarySignal = obj.getSecondarySignal();
            s.secondaryGain = obj.getSecondaryGain();
        end

        function delete(obj)
            if ~isempty(obj.Handle) && libisloaded(obj.Lib)
                try, calllib(obj.Lib, "MCCMSG_DestroyObject", obj.Handle); catch, end
            end
        end
    end

    methods (Static)
        function f = defaultSdkFolder()
            f = "C:\Program Files\Molecular Devices\MultiClamp 700B Commander\3rd Party Support\AxMultiClampMsg";
        end
    end

    methods (Access = private)
        function load(obj, folder)
            if libisloaded(obj.Lib), return; end
            dll = fullfile(folder, obj.Lib + ".dll");
            hdr = fullfile(folder, obj.Lib + ".h");
            if ~isfile(dll) || ~isfile(hdr)
                error("MultiClamp700B:sdk", ...
                    "AxMultiClampMsg.dll/.h not found in %s. Install MultiClamp 700B Commander or pass SdkFolder=.", folder);
            end
            loadlibrary(dll, hdr);
        end

        function select(obj, channel, serial)
            % Walk the amplifiers Commander knows about and pick the requested one.
            err = libpointer("int32Ptr", 0);
            model = libpointer("uint32Ptr", 0);
            sn = libpointer("int8Ptr", zeros(1, 16, "int8"));
            com = libpointer("uint32Ptr", 0); dev = libpointer("uint32Ptr", 0); chan = libpointer("uint32Ptr", 0);
            ok = calllib(obj.Lib, "MCCMSG_FindFirstMultiClamp", obj.Handle, model, sn, uint32(16), com, dev, chan, err);
            while ok
                thisSn = string(char(nonzeros(sn.Value)'));
                if model.Value == obj.HwType700B && chan.Value == channel && (serial == "" || serial == thisSn)
                    calllib(obj.Lib, "MCCMSG_SelectMultiClamp", obj.Handle, model.Value, sn, ...
                        com.Value, dev.Value, chan.Value, err);
                    obj.check(err, "SelectMultiClamp");
                    obj.SerialNumber = thisSn;
                    obj.Channel = channel;
                    return
                end
                ok = calllib(obj.Lib, "MCCMSG_FindNextMultiClamp", obj.Handle, model, sn, uint32(16), com, dev, chan, err);
            end
            error("MultiClamp700B:notFound", "No MultiClamp 700B channel %d found. Is Commander running?", channel);
        end

        function call(obj, fn, varargin)
            err = libpointer("int32Ptr", 0);
            calllib(obj.Lib, fn, obj.Handle, varargin{:}, err);
            obj.check(err, fn);
        end

        function v = callOut(obj, fn, ptrType)
            err = libpointer("int32Ptr", 0);
            p = libpointer(ptrType, 0);
            calllib(obj.Lib, fn, obj.Handle, p, err);
            obj.check(err, fn);
            v = double(p.Value);
        end

        function check(obj, err, what)
            if err.Value ~= 0   % MCCMSG_ERROR_NOERROR
                msg = repmat(' ', 1, 256);
                try
                    [~, ~, msg] = calllib(obj.Lib, "MCCMSG_BuildErrorText", obj.Handle, err.Value, msg, uint32(256));
                catch
                    msg = sprintf("error code %d", err.Value);
                end
                error("MultiClamp700B:sdk", "%s failed: %s", what, strtrim(msg));
            end
        end
    end
end

function v = ifelse(c, a, b)
    if c, v = a; else, v = b; end
end

classdef EPAgentSim < handle
    %EPAGENTSIM A simulated cell and amplifier for the experiment agent (no hardware).
    %
    %   b = EPAgentSim(OutDir=tempdir);
    %   ag = EPAgent(Client=..., Backend=b);
    %
    %   The same interface as EPAgentRig. The cell is the Smart IV's model
    %   neuron (simNeuron: leak, Ih sag, adaptation, spikes) with spontaneous
    %   EPSCs and IPSCs (simSynapticTrace, chloride reversal ECl). RC checks
    %   return the model's values, with Rin underestimated when the IC pulse
    %   is short for tau, and Rs growing by RsPerMinute. Tools finish after
    %   a short delay instead of their real duration. Figures and the report
    %   go to OutDir. For trying the agent and for tests.

    properties
        Channel (1,1) double = 1
        OutDir (1,1) string = string(tempdir)
        Rate (1,1) double = 10000
        Cell = struct("EL", -70, "gL", 5, "C", 100, "gh", 3, "Vth", -50, "blockPA", 2000)
        Rs0 (1,1) double = 12
        RsPerMinute (1,1) double = 0
        ECl (1,1) double = -70
        EHz (1,1) double = 4
        IHz (1,1) double = 2
        Delay (1,1) double = 0.1          % s before a tool "finishes"
        HealthChecks (1,1) logical = true % passed to the smart IV
    end

    properties (SetAccess = private)
        Mode (1,1) string = "VC"
        HoldVC (1,1) double = -70         % mV
        HoldIC (1,1) double = 0           % pA
        EnableVC (1,1) logical = true
        EnableIC (1,1) logical = false
        Events = struct("label", {}, "details", {})
        T0 = []
        Busy (1,1) logical = false
        LastRC = []
    end

    properties (Access = private)
        Timer = []
        Stem (1,1) string = ""
    end

    methods
        function obj = EPAgentSim(opts)
            arguments
                opts.?EPAgentSim
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
            obj.T0 = tic;
            obj.Stem = fullfile(obj.OutDir, "sim_" + string(datetime("now", "Format", "yyyyMMdd_HHmmss")));
        end

        function s = state(obj)
            s = struct("channel", obj.Channel, "mode", obj.Mode, "simulated", true);
            [s.holding, s.holdingUnits, s.holdingEnabled] = obj.holding();
            s.primaryMean = obj.primaryMean();
            s.primaryUnits = ifelse(obj.Mode == "VC", "pA", "mV");
            s.recording = true; s.recordingSeconds = toc(obj.T0);
            s.lastRC = obj.LastRC;
            s.protocols = strings(0, 1);
        end

        function start(obj, name, in, fcn)
            obj.Busy = true;
            files = strings(0, 1);
            switch name
                case "rc_check"
                    r = obj.rc(in.pulses, in.pulse_ms);
                    obj.LastRC = r;
                    res = agentResults("rc", r);
                case "set_mode"
                    obj.Mode = string(in.mode);
                    res = obj.state(); res = rmfield(res, ["lastRC", "protocols"]);
                    res.summary = sprintf("Now in %s, holding %g %s (%s)", obj.Mode, res.holding, res.holdingUnits, ...
                        ifelse(res.holdingEnabled, "on", "off"));
                case "set_holding"
                    if obj.Mode == "VC", obj.HoldVC = in.value; obj.EnableVC = in.enable;
                    else, obj.HoldIC = in.value; obj.EnableIC = in.enable; end
                    res = obj.state(); res = rmfield(res, ["lastRC", "protocols"]);
                    res.summary = sprintf("Holding %g %s (%s); primary %.1f %s", res.holding, res.holdingUnits, ...
                        ifelse(res.holdingEnabled, "on", "off"), res.primaryMean, res.primaryUnits);
                case "run_smart_iv"
                    if obj.Mode ~= "IC"
                        res = struct("error", "The smart IV needs current clamp; the amplifier is in " + obj.Mode + ".");
                    else
                        iv = EPSmartIV(StepMV=in.step_mv, StepMs=in.step_ms, Interval=in.interval_s, MaxPA=in.max_pa, ...
                            SaveResults=false, CheckHealth=obj.HealthChecks);
                        iv.simulate(@(st, fs) simNeuron(st, fs, obj.Cell));
                        res = agentResults("iv", iv.Summary);
                        f = obj.next("iv", ".png");
                        try
                            v = EPSmartIVView(iv, Visible=false); v.update(iv); v.savePNG(f); delete(v);
                            files = f;
                        catch
                        end
                    end
                case "record_spontaneous"
                    [y, units, hold] = obj.spont(in.seconds);
                    [s, ev] = analyzeSpont(y, obj.Rate, Mode=obj.Mode, Units=units, Direction=string(in.direction), Holding=hold);
                    f = obj.next("spont", ".png");
                    plotSpont(y, obj.Rate, s, ev, f); files = f;
                    res = agentResults("spont", s);
                case "run_protocol"
                    res = struct("error", "Protocols are not simulated.");
                case "wait"
                    res = struct("waited", in.seconds, "summary", sprintf("Waited %g s (simulated)", in.seconds));
                case "add_note"
                    obj.logEvent("note", struct("text", string(in.text)));
                    res = struct("ok", true, "summary", "Note: " + string(in.text));
                otherwise
                    res = struct("error", "Unknown tool " + name);
            end
            obj.Timer = timer(StartDelay=obj.Delay, TimerFcn=@(~, ~) obj.deliver(fcn, res, files), Name="EPAgentSim");
            start(obj.Timer);
        end

        function tf = busy(obj)
            tf = obj.Busy;
        end

        function cancel(obj)
            obj.kill(); obj.Busy = false;
        end

        function s = snapshot(obj)
            s = struct("mode", obj.Mode, "holdVC", obj.HoldVC, "holdIC", obj.HoldIC, ...
                "enableVC", obj.EnableVC, "enableIC", obj.EnableIC);
        end

        function msg = restore(obj, s)
            msg = "";
            if isempty(s), return; end
            changed = obj.Mode ~= s.mode || obj.HoldVC ~= s.holdVC || obj.HoldIC ~= s.holdIC || ...
                obj.EnableVC ~= s.enableVC || obj.EnableIC ~= s.enableIC;
            obj.Mode = s.mode; obj.HoldVC = s.holdVC; obj.HoldIC = s.holdIC;
            obj.EnableVC = s.enableVC; obj.EnableIC = s.enableIC;
            if changed, msg = sprintf("Restored %s, holding %g mV (VC) / %g pA (IC).", s.mode, s.holdVC, s.holdIC); end
        end

        function h = health(obj) %#ok<MANU>
            h = [];                       % no RC check running alongside
        end

        function logEvent(obj, label, details)
            obj.Events(end+1) = struct("label", string(label), "details", details);
        end

        function b = outBase(obj)
            b = obj.Stem + "_agent";
        end

        function tf = isAlive(obj) %#ok<MANU>
            tf = true;
        end

        function delete(obj)
            obj.kill();
        end
    end

    methods (Access = private)
        function [v, u, on] = holding(obj)
            if obj.Mode == "VC", v = obj.HoldVC; u = "mV"; on = obj.EnableVC;
            else, v = obj.HoldIC; u = "pA"; on = obj.EnableIC; end
        end

        function R = rin(obj)
            p = obj.Cell;
            h = 1 / (1 + exp((p.EL + 85) / 6));
            R = 1000 / (p.gL + p.gh * h);             % MOhm
        end

        function m = primaryMean(obj)
            if obj.Mode == "VC"
                v = obj.HoldVC * obj.EnableVC;
                m = (v - obj.Cell.EL) / obj.rin() * 1000 - 15;    % pA, with a little leak
            else
                m = obj.Cell.EL + obj.HoldIC * obj.EnableIC * obj.rin() / 1000;
            end
        end

        function r = rc(obj, pulses, pulseMs)
            R = obj.rin(); tau = R * obj.Cell.C / 1000;
            Rs = obj.Rs0 + obj.RsPerMinute * toc(obj.T0) / 60;
            [hold, ~, on] = obj.holding();
            r = struct("mode", obj.Mode, "Rs", NaN, "Rm", NaN, "Cm", obj.Cell.C * (1 + 0.03 * randn), "tau", tau, ...
                "Rt", NaN, "baseline", obj.primaryMean() + 0.5 * randn, "holding", hold * on, ...
                "pulses", pulses, "pulseMs", pulseMs);
            if obj.Mode == "VC"
                r.Rs = Rs * (1 + 0.03 * randn); r.Rm = R * (1 + 0.03 * randn); r.Rt = r.Rs + r.Rm;
            else
                r.Rt = R * (1 - exp(-pulseMs / tau)) * (1 + 0.02 * randn);
                r.Rm = r.Rt;
                r.tau = tau * (1 + 0.05 * randn);
            end
        end

        function [y, units, hold] = spont(obj, seconds)
            [hold, ~, on] = obj.holding(); hold = hold * on;
            if obj.Mode == "VC"
                y = simSynapticTrace(obj.Rate, seconds, HoldingMV=hold, ECl=obj.ECl, EHz=obj.EHz, IHz=obj.IHz, ...
                    HoldPA=obj.primaryMean());
                units = "pA";
            else
                % PSPs: the currents at rest through the input resistance (no membrane filtering)
                vr = obj.primaryMean();
                I = simSynapticTrace(obj.Rate, seconds, HoldingMV=vr, ECl=obj.ECl, EHz=obj.EHz, IHz=obj.IHz, ...
                    HoldPA=0, NoisePA=1);
                y = vr - I * obj.rin() / 1000;
                units = "mV";
            end
        end

        function f = next(obj, kind, ext)
            k = 1;
            while isfile(obj.Stem + "_" + kind + k + ext), k = k + 1; end
            f = obj.Stem + "_" + kind + k + ext;
        end

        function deliver(obj, fcn, res, files)
            obj.kill(); obj.Busy = false;
            fcn(res, files);
        end

        function kill(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = [];
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

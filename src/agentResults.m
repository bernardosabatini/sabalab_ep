function r = agentResults(kind, s)
%AGENTRESULTS The short result an agent tool returns to Claude, with a one-line summary.
%
%   r = agentResults("iv", ivSummary)        % from EPSmartIV.Summary
%   r = agentResults("spont", spontSummary)  % from analyzeSpont
%   r = agentResults("rc", rcResult)         % one EPRCCheck result (or the simulator's)
switch kind
    case "iv"
        r = rmfieldIf(s, ["channel", "lowestMV"]);
        c = s.cell;
        t = sprintf("IV: %s. Vrest %.1f mV, Rin %.0f MOhm, tau %.1f ms; step %g pA, %d sweeps", ...
            s.stopReason, c.Vrest, c.Rin, c.tau, s.deltaPA, s.nSweeps);
        if isfield(s, "sagRatio"), t = t + sprintf("; sag %.2f at %g pA", s.sagRatio, s.sagAtPA); end
        if isfield(s, "rheobasePA") && isfinite(s.rheobasePA)
            t = t + sprintf("; rheobase %g pA (%g-%g), threshold %.1f mV, AP %.0f mV, half-width %.2f ms, max %.0f Hz at %g pA", ...
                s.rheobasePA, s.rheobaseBracketPA(1), s.rheobaseBracketPA(2), s.threshold, s.apAmplitude, ...
                s.apHalfWidth, s.maxRateHz, s.maxRateAtPA);
        end
        r.summary = t;
    case "spont"
        r = s;
        t = sprintf("Spontaneous, %s, %g s", s.mode, s.seconds);
        if ~isempty(s.holding), t = t + sprintf(" at %g %s", s.holding, ifelse(s.mode == "VC", "mV", "pA")); end
        for d = ["inward", "outward"]
            if isfield(s, d)
                e = s.(d);
                if e.count == 0, t = t + sprintf("; %s: no events", d); continue; end
                t = t + sprintf("; %s: %d events, %.2f Hz, amplitude %.1f %s (median), rise %.2f ms, decay %.1f ms", ...
                    d, e.count, e.frequencyHz, e.amplitudeMedian, s.units, e.rise1090MsMedian, e.averageEventDecayMs);
            end
        end
        t = t + sprintf("; noise %.1f %s RMS, drift %.1f %s", s.(firstDir(s)).noiseRMS, s.units, s.drift, s.units);
        r.summary = t;
    case "rc"
        if s.mode == "VC"
            r = struct("mode", "VC", "Rs", s.Rs, "Rm", s.Rm, "Cm", s.Cm, "Ihold", s.baseline, "Rt", s.Rt, ...
                "holding", s.holding, "pulses", s.pulses, "pulseMs", s.pulseMs);
            r.summary = sprintf("RC (VC at %g mV): Rs %.1f MOhm, Rm %.0f MOhm, Cm %.1f pF, Ihold %.0f pA", ...
                s.holding, s.Rs, s.Rm, s.Cm, s.baseline);
        else
            r = struct("mode", "IC", "Vrest", s.baseline, "Rin", s.Rt, "tau", s.tau, "Cm", s.Cm, "Rt", s.Rt, ...
                "holding", s.holding, "pulses", s.pulses, "pulseMs", s.pulseMs);
            r.summary = sprintf("RC (IC, %g pA held): Vrest %.1f mV, Rin %.0f MOhm, tau %.1f ms, Cm %.1f pF", ...
                s.holding, s.baseline, s.Rt, s.tau, s.Cm);
            if s.pulseMs < 5 * s.tau
                r.warning = sprintf("The %g ms pulse is shorter than 5 tau (%.0f ms): Rin is underestimated.", s.pulseMs, 5 * s.tau);
                r.summary = r.summary + " (pulse too short for tau: Rin underestimated)";
            end
        end
    otherwise
        error("agentResults:kind", "Unknown kind %s", kind);
end
end

function s = rmfieldIf(s, f)
s = rmfield(s, f(isfield(s, f)));
end

function d = firstDir(s)
d = "inward"; if ~isfield(s, d), d = "outward"; end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function [s, ev] = analyzeSpont(y, fs, opts)
%ANALYZESPONT Spontaneous events in one recorded segment: detection and a summary.
%
%   [s, ev] = analyzeSpont(y, fs, Mode="VC", Units="pA", Direction="inward")
%
%   Direction: "inward" (EPSC-like: downward currents in VC, upward
%   potentials in IC), "outward" (the opposite), or "both". ev holds
%   detectEvents' output per direction (ev.inward, ev.outward). s is the
%   short summary the experiment agent reads (no traces): per direction the
%   count, frequency, amplitude median and IQR, rise, decay (per event and
%   of the average event), charge, the noise and detection threshold, the
%   overlap fraction, and the trace's mean and drift (median of the first
%   vs last 5 s).
arguments
    y (:,1) double
    fs (1,1) double
    opts.Mode (1,1) string = "VC"
    opts.Units (1,1) string = "pA"
    opts.Direction (1,1) string {mustBeMember(opts.Direction, ["inward", "outward", "both"])} = "inward"
    opts.Holding = []
end
dirs = opts.Direction; if dirs == "both", dirs = ["inward", "outward"]; end
s = struct("mode", opts.Mode, "units", opts.Units, "seconds", numel(y) / fs, "holding", opts.Holding);
n5 = min(numel(y), round(5 * fs));
s.mean = mean(y);
s.drift = median(y(end - n5 + 1:end)) - median(y(1:n5));
ev = struct();
qu = "fC"; if opts.Units == "mV", qu = "mV*ms"; end
for d = dirs
    sg = -1;
    if (d == "inward") == (opts.Mode == "IC"), sg = 1; end
    e = detectEvents(y, fs, Sign=sg);
    ev.(d) = e;
    r = struct();
    r.count = e.n;
    r.frequencyHz = e.frequency;
    r.amplitudeMedian = med(e.amplitude); r.amplitudeIQR = iqr_(e.amplitude);
    r.rise1090MsMedian = med(e.rise);
    r.decayMsMedian = med(e.decay);
    r.averageEventRiseMs = e.averageRise; r.averageEventDecayMs = e.averageDecay; r.averagedEvents = e.average.n;
    r.chargeMedian = med(e.charge); r.chargeUnits = qu;
    r.interEventMsMedian = med(e.interval * 1000);
    r.noiseRMS = e.noise; r.minAmplitude = e.minAmplitude;
    r.overlapFraction = e.overlapFraction;
    r.templateRiseMs = e.template.riseMs; r.templateDecayMs = e.template.decayMs;
    s.(d) = r;
end
end

function m = med(x)
x = x(isfinite(x));
if isempty(x), m = NaN; else, m = median(x); end
end

function q = iqr_(x)
x = sort(x(isfinite(x)));
if numel(x) < 4, q = NaN; return; end
q = interp1(linspace(0, 1, numel(x)), x, 0.75) - interp1(linspace(0, 1, numel(x)), x, 0.25);
end

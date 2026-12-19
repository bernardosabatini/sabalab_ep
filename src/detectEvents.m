function ev = detectEvents(y, fs, opts)
%DETECTEVENTS Find spontaneous synaptic events by template matching.
%
%   ev = detectEvents(y, fs)                      % y: a current (pA) or voltage (mV) trace
%   ev = detectEvents(y, fs, Sign=1, Threshold=4) % outward events, stricter
%
%   Template matching (Clements & Bekkers 1997): a template event (a flat
%   1 ms, then a rise and a decay) slides along the trace, is scaled and
%   offset to fit at each point, and the detection criterion is the scale
%   over the standard error of the fit. An event starts where the criterion
%   peaks above Threshold. With Refine on, a second pass uses a template
%   fitted to the average of the first pass's isolated events.
%
%   Sign = -1 for downward events (EPSCs at negative holding potentials),
%   +1 for upward ones (IPSCs at 0 mV, PSPs in current clamp).
%
%   ev: n, index (onset sample), time (s), amplitude (positive, y's units),
%   rise (10-90%, ms), decay (to 1/e, ms; NaN when the next event comes
%   first), charge (y's units x ms, e.g. pA x ms = fC), interval (to the
%   next event, s), and for the trace: frequency (Hz), noise (RMS, robust),
%   minAmplitude, template (riseMs, decayMs), average (t in ms, y, from 2 ms
%   before onset; isolated events only, sign removed), averageRise,
%   averageDecay (ms, a single-exponential fit), overlapFraction (events
%   within 3 decay constants of the next), duration (s).
arguments
    y (:,1) double
    fs (1,1) double
    opts.Sign (1,1) double {mustBeMember(opts.Sign, [-1 1])} = -1
    opts.RiseMs (1,1) double = 0.5
    opts.DecayMs (1,1) double = 5
    opts.Threshold (1,1) double = 4
    opts.MinAmplitude (1,1) double = NaN     % default 2.5 x noise
    opts.Refine (1,1) logical = true
end
N = numel(y);
yd = opts.Sign * (y - movmedian(y, max(3, round(0.2 * fs))));     % events point up
noise = 1.4826 * median(abs(diff(yd))) / sqrt(2);                 % white-noise RMS, little biased by events
minAmp = opts.MinAmplitude;
if isnan(minAmp), minAmp = 2.5 * noise; end
tr = opts.RiseMs; td = opts.DecayMs;
ev = pass(yd, fs, tr, td, opts.Threshold, minAmp);
if opts.Refine && ev.n >= 5
    [~, ~, ~, fr, fd] = average(yd, fs, ev.index, td);
    if isfinite(fr) && isfinite(fd)
        tr = min(max(fr / 2.2, 0.1), 5); td = min(max(fd, 1), 50);
        ev = pass(yd, fs, tr, td, opts.Threshold, minAmp);
    end
end
[ev.average.t, ev.average.y, nAvg, ev.averageRise, ev.averageDecay] = average(yd, fs, ev.index, td);
ev.average.n = nAvg;
ev.sign = opts.Sign;
ev.noise = noise;
ev.minAmplitude = minAmp;
ev.threshold = opts.Threshold;
ev.template = struct("riseMs", tr, "decayMs", td);
ev.duration = N / fs;
ev.frequency = ev.n / ev.duration;
ev.time = (ev.index - 1) / fs;
ev.interval = [diff(ev.time); NaN];
ev.overlapFraction = 0;
if ev.n > 1, ev.overlapFraction = mean(ev.interval(1:end-1) < 3 * td / 1000); end
end

function ev = pass(yd, fs, tr, td, thr, minAmp)
N = numel(yd);
pre = round(1e-3 * fs);
L = pre + round(5 * td / 1000 * fs);
t = (0:L - pre - 1)' / fs * 1000;
shape = (1 - exp(-t / tr)) .* exp(-t / td);
T = [zeros(pre, 1); shape / max(shape)];
empty = struct("n", 0, "index", zeros(0, 1), "amplitude", zeros(0, 1), "rise", zeros(0, 1), ...
    "decay", zeros(0, 1), "charge", zeros(0, 1));
if N < 2 * L, ev = empty; return; end
cs = [0; cumsum(yd)]; Sy = cs(L+1:end) - cs(1:end-L);
cs2 = [0; cumsum(yd .^ 2)]; Syy = cs2(L+1:end) - cs2(1:end-L);
STy = conv(yd, flipud(T), "valid");
ST = sum(T); STT = sum(T .^ 2);
scale = (STy - ST * Sy / L) / (STT - ST ^ 2 / L);
offset = (Sy - scale * ST) / L;
SSE = Syy + scale .^ 2 * STT + L * offset .^ 2 - 2 * (scale .* STy + offset .* Sy - scale .* offset * ST);
dc = scale ./ sqrt(max(SSE, eps) / (L - 1));
above = dc > thr & scale > 0;
d = diff([false; above; false]);
s0 = find(d == 1); s1 = find(d == -1) - 1;
k = zeros(numel(s0), 1);
for j = 1:numel(s0)
    [~, m] = max(dc(s0(j):s1(j))); k(j) = s0(j) + m - 1;
end
onset = k + pre;
% events closer than 1 ms are one event
keep = true(size(onset)); keep(2:end) = diff(onset) > round(1e-3 * fs);
onset = onset(keep);
% measure each event
ys = movmean(yd, 3);
nb = round(2e-3 * fs);
riseWin = round(max(2, 6 * tr) / 1000 * fs);
tail = round(5 * td / 1000 * fs);
n = numel(onset);
amp = NaN(n, 1); rise = NaN(n, 1); dec = NaN(n, 1); q = NaN(n, 1);
for j = 1:n
    o = onset(j);
    if o - nb < 1 || o + riseWin > N, continue; end
    base = mean(yd(o - nb : o - 1));
    [pk, ip] = max(ys(o : o + riseWin)); ip = o + ip - 1;
    a = pk - base;
    if a < minAmp, continue; end
    amp(j) = a;
    r = ys(o:ip) - base;
    rise(j) = (cross(r, 0.9 * a) - cross(r, 0.1 * a)) / fs * 1000;
    nxt = N; if j < n, nxt = onset(j + 1) - 1; end
    stop = min([nxt, ip + tail, N]);
    c = cross(a - (ys(ip:stop) - base), a * (1 - exp(-1)));   % falls to 1/e of the peak
    if isfinite(c), dec(j) = c / fs * 1000; end
    q(j) = sum(yd(o : min(nxt, o + tail)) - base) / fs * 1000;
end
ok = isfinite(amp);
ev = empty;
ev.n = nnz(ok); ev.index = onset(ok); ev.amplitude = amp(ok); ev.rise = rise(ok); ev.decay = dec(ok); ev.charge = q(ok);
end

function x = cross(r, level)
% first (fractional) sample where r reaches level, from 0
i = find(r >= level, 1);
if isempty(i), x = NaN; return; end
if i == 1, x = 0; return; end
x = i - 2 + (level - r(i - 1)) / (r(i) - r(i - 1));
end

function [t, avg, nUsed, rise, decay] = average(yd, fs, idx, td)
% the average of isolated events, from 2 ms before onset; its rise and decay
pre = round(2e-3 * fs); L = round(6 * td / 1000 * fs);
t = ((-pre:L)' / fs) * 1000; avg = NaN(size(t)); nUsed = 0; rise = NaN; decay = NaN;
if isempty(idx), return; end
gap = [Inf; diff(idx)]; nextGap = [diff(idx); Inf];
iso = idx(gap > pre & nextGap > L & idx - pre >= 1 & idx + L <= numel(yd));
if isempty(iso), return; end
segs = zeros(numel(t), numel(iso));
for j = 1:numel(iso)
    s = yd(iso(j) - pre : iso(j) + L);
    segs(:, j) = s - mean(s(1:pre));
end
avg = mean(segs, 2); nUsed = numel(iso);
[a, ip] = max(avg);
if a <= 0, return; end
r = avg(pre + 1 : ip);
rise = (cross(r, 0.9 * a) - cross(r, 0.1 * a)) / fs * 1000;
seg = avg(ip:end); tt = (0:numel(seg) - 1)' / fs * 1000;
use = seg > 0.1 * a & seg < 0.9 * a;
use(find(~use & tt > 0 & seg <= 0.1 * a, 1):end) = false;      % stop at the first fall below 10%
if nnz(use) >= 5
    p = polyfit(tt(use), log(seg(use) / a), 1);
    if p(1) < 0, decay = -1 / p(1); end
end
end

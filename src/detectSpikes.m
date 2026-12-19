function s = detectSpikes(v, fs, opts)
%DETECTSPIKES Action potentials in a membrane-potential trace.
%
%   s = detectSpikes(v, fs)          % v in mV, fs in Hz
%   s = detectSpikes(v, fs, DvdtThreshold=20, MinAmplitude=15)
%
%   A spike starts where dV/dt first rises above DvdtThreshold (mV/ms): that
%   point is its threshold. It counts when the peak that follows (within
%   2.5 ms) is at least MinAmplitude mV above the threshold. A new spike can
%   only start once V has fallen back below the previous threshold.
%
%   s.n           number of spikes
%   s.index       sample of each peak
%   s.time        s, of each peak (sample 1 = 0)
%   s.threshold   mV, V where dV/dt crossed DvdtThreshold
%   s.peak        mV
%   s.amplitude   mV, peak - threshold
%   s.halfWidth   ms, width at half amplitude (NaN if it doesn't close)
%   s.ahp         mV, minimum within 10 ms after the peak (or before the next spike)
arguments
    v (:,1) double
    fs (1,1) double {mustBePositive}
    opts.DvdtThreshold (1,1) double = 20
    opts.MinAmplitude (1,1) double = 15
end
n = numel(v);
dt = 1000 / fs;                                   % ms per sample
dv = [0; diff(v)] / dt;                           % mV/ms at each sample (from the previous one)
if n >= 3, dv = movmean(dv, 2); end               % a little smoothing against single-sample noise
win = max(2, round(2.5e-3 * fs));
s = struct("n", 0, "index", zeros(0, 1), "time", zeros(0, 1), "threshold", zeros(0, 1), ...
    "peak", zeros(0, 1), "amplitude", zeros(0, 1), "halfWidth", zeros(0, 1), "ahp", zeros(0, 1));
i = 2;
while i <= n
    if dv(i) <= opts.DvdtThreshold, i = i + 1; continue; end
    i0 = i - 1;                                   % threshold point
    thr = v(i0);
    seg = i : min(n, i + win);
    [pk, k] = max(v(seg));
    ip = seg(k);
    if pk - thr < opts.MinAmplitude
        i = i + 1; continue
    end
    % back below threshold before looking for the next one
    back = find(v(ip:end) < thr, 1);
    if isempty(back), iEnd = n; else, iEnd = ip + back - 1; end
    half = thr + (pk - thr) / 2;
    up = find(v(i0:ip) >= half, 1) + i0 - 1;
    dn = find(v(ip:iEnd) < half, 1) + ip - 1;
    hw = NaN;
    if ~isempty(up) && ~isempty(dn) && up > 1
        tUp = up - 1 + (half - v(up - 1)) / (v(up) - v(up - 1));
        tDn = dn - 1 + (half - v(dn - 1)) / (v(dn) - v(dn - 1));
        hw = (tDn - tUp) * dt;
    end
    s.n = s.n + 1;
    s.index(end+1, 1) = ip;
    s.time(end+1, 1) = (ip - 1) / fs;
    s.threshold(end+1, 1) = thr;
    s.peak(end+1, 1) = pk;
    s.amplitude(end+1, 1) = pk - thr;
    s.halfWidth(end+1, 1) = hw;
    s.ahp(end+1, 1) = NaN;
    i = iEnd + 1;
end
for k = 1:s.n
    last = min(n, s.index(k) + round(0.01 * fs));
    if k < s.n, last = min(last, s.index(k + 1) - win); end
    if last > s.index(k), s.ahp(k) = min(v(s.index(k):last)); end
end
end

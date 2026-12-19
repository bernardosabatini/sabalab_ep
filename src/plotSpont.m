function plotSpont(y, fs, s, ev, file)
%PLOTSPONT Spontaneous events figure, saved as a PNG: trace, average event, histograms.
%
%   plotSpont(y, fs, s, ev, "cell1_spont1.png")   % s, ev from analyzeSpont
f = figure(Visible="off", Position=[100 100 1100 620], Color="w");
cleanup = onCleanup(@() close(f));
dirs = string(fieldnames(ev))';
col = struct("inward", [0.85 0.33 0.1], "outward", [0 0.45 0.74]);
t = (0:numel(y) - 1)' / fs;
step = max(1, floor(numel(y) / 40000));        % enough points to draw quickly
ax = subplot(2, 3, [1 2 3]); hold(ax, "on");
plot(ax, t(1:step:end), y(1:step:end), Color=[0.4 0.4 0.4], LineWidth=0.5);
for d = dirs
    e = ev.(d);
    if e.n, plot(ax, t(e.index), y(e.index), "v", MarkerSize=3, Color=col.(d), MarkerFaceColor=col.(d)); end
end
xlabel(ax, "Time (s)"); ylabel(ax, s.units);
ttl = sprintf("Spontaneous events, %s", s.mode);
if ~isempty(s.holding), ttl = ttl + sprintf(" at %g %s", s.holding, ifelse(s.mode == "VC", "mV", "pA")); end
for d = dirs, ttl = ttl + sprintf("   %s: %d (%.2f Hz)", d, ev.(d).n, ev.(d).frequency); end
title(ax, ttl, FontWeight="normal");
ax = subplot(2, 3, 4); hold(ax, "on");
for d = dirs
    e = ev.(d);
    if e.average.n, plot(ax, e.average.t, e.sign * e.average.y, Color=col.(d), LineWidth=1.5, DisplayName=sprintf("%s (n=%d)", d, e.average.n)); end
end
xlabel(ax, "ms"); ylabel(ax, s.units); title(ax, "Average event", FontWeight="normal");
if ~isempty(ax.Children), legend(ax, Location="best", Box="off"); end
ax = subplot(2, 3, 5); hold(ax, "on");
for d = dirs
    if ev.(d).n, histogram(ax, ev.(d).amplitude, 30, FaceColor=col.(d), EdgeColor="none", FaceAlpha=0.6); end
end
xlabel(ax, "Amplitude (" + s.units + ")"); ylabel(ax, "Events"); title(ax, "Amplitudes", FontWeight="normal");
ax = subplot(2, 3, 6); hold(ax, "on");
for d = dirs
    iei = ev.(d).interval(isfinite(ev.(d).interval)) * 1000;
    if ~isempty(iei), histogram(ax, iei, 30, FaceColor=col.(d), EdgeColor="none", FaceAlpha=0.6); end
end
xlabel(ax, "Inter-event interval (ms)"); ylabel(ax, "Events"); title(ax, "Intervals", FontWeight="normal");
exportgraphics(f, file, Resolution=110);
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

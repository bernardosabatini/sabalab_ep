function testSmartIV()
%TESTSMARTIV Smart IV decisions and analysis against a model neuron (no hardware).
%
%   Checks detectSpikes on a synthetic train, then runs EPSmartIV.simulate on
%   a model cell (leak, Ih sag, adaptation, spikes, depolarization block):
%   the probe's Vrest and Rin, the planned step, reaching -110 mV, ~10 mV
%   subthreshold spacing, the rheobase bracket, the stop rule; then a cell
%   that blocks early, an unhealthy cell, and a supplied RC check.
here = fileparts(mfilename("fullpath"));
addpath(fullfile(here, "..", "src"));
fails = 0;

%% detectSpikes
fs = 10000;
v = -65 * ones(5000, 1);
on = [1000 1800 2700 3700];
for k = on
    v(k:k+2) = [-45 0 35]; v(k+3:k+8) = linspace(20, -60, 6);
end
v = v + 0.2 * randn(size(v));
s = detectSpikes(v, fs);
fails = fails + check("detectSpikes count", s.n == 4, sprintf("%d", s.n));
fails = fails + check("detectSpikes peaks", all(abs(s.peak - 35) < 2), mat2str(s.peak', 3));
fails = fails + check("detectSpikes threshold", all(s.threshold < -40), mat2str(s.threshold', 3));
fails = fails + check("detectSpikes half-width", all(s.halfWidth > 0.1 & s.halfWidth < 1), mat2str(s.halfWidth', 2));
fails = fails + check("detectSpikes quiet trace", detectSpikes(-65 + 0.3 * randn(5000, 1), fs).n == 0, "");

%% a normal cell
cellA = struct("EL", -70, "gL", 5, "C", 100, "gh", 3, "Vth", -50, "blockPA", 2000);
iv = EPSmartIV(StepMV=10, SaveResults=false);
sm = iv.simulate(@(st, fs) model(st, fs, cellA));
sw = iv.Sweeps;
fprintf("normal cell: %s; %d sweeps\n", sm.stopReason, numel(sw));
fprintf("  I: %s\n  Vss: %s\n  n: %s\n", mat2str([sw.I]), mat2str(round([sw.Vss])), mat2str([sw.nSpikes]));
c = iv.Cell;
fails = fails + check("Vrest from the probe", abs(c.Vrest - (-70)) < 4, sprintf("%.1f mV", c.Vrest));
fails = fails + check("Rin from the probe", c.Rin > 140 && c.Rin < 230, sprintf("%.0f MOhm", c.Rin));
fails = fails + check("planned step", iv.DeltaPA == 50, sprintf("%g pA", iv.DeltaPA));
fails = fails + check("reached the bottom", min([sw.Vss]) < -105 && min([sw.Vss]) > -125, sprintf("%.1f mV", min([sw.Vss])));
sub = sw([sw.nSpikes] == 0 & [sw.purpose] ~= "refine");
[~, o] = sort([sub.I]); dv = diff([sub(o).Vss]);
fails = fails + check("subthreshold spacing ~10 mV", median(dv) > 7 && median(dv) < 13 && all(dv > 3 & dv < 20), mat2str(round(dv, 1)));
fails = fails + check("rheobase", sm.rheobasePA > 70 && sm.rheobasePA < 140, sprintf("%g pA", sm.rheobasePA));
fails = fails + check("rheobase refined", diff(sm.rheobaseBracketPA) <= 20, mat2str(sm.rheobaseBracketPA));
fails = fails + check("sag measured", sm.sagRatio > 0.05 && sm.sagRatio < 0.6, sprintf("%.2f", sm.sagRatio));
fails = fails + check("threshold", sm.threshold > -56 && sm.threshold < -44, sprintf("%.1f mV", sm.threshold));
fails = fails + check("stopped at full spiking", contains(sm.stopReason, "spik"), sm.stopReason);
fails = fails + check("count rises", sm.maxRateHz > 20, sprintf("%.0f Hz at %g pA", sm.maxRateHz, sm.maxRateAtPA));
fails = fails + check("sweep count", numel(sw) >= 10 && numel(sw) <= 24, sprintf("%d", numel(sw)));
fails = fails + check("JSON-able summary", ~isempty(jsonencode(sm)), "");

%% the results window
v = EPSmartIVView(iv, Visible=false);
v.update(iv);
png = fullfile(here, "..", "docs", "smart_iv.png");
v.savePNG(png);
fails = fails + check("results window", isfile(png), png);
delete(v);

%% a cell that blocks early
cellB = cellA; cellB.blockPA = 300;
iv = EPSmartIV(StepMV=10, SaveResults=false);
sm = iv.simulate(@(st, fs) model(st, fs, cellB));
fprintf("blocking cell: %s; n = %s\n", sm.stopReason, mat2str([iv.Sweeps.nSpikes]));
fails = fails + check("depolarization block", sm.stopReason == "depolarization block", sm.stopReason);

%% 20 mV steps: half as many subthreshold sweeps
iv = EPSmartIV(StepMV=20, SaveResults=false);
iv.simulate(@(st, fs) model(st, fs, cellA));
fails = fails + check("20 mV steps", iv.DeltaPA == 100, sprintf("%g pA", iv.DeltaPA));

%% unhealthy cell
cellC = cellA; cellC.EL = -30; cellC.Vth = 0;
iv = EPSmartIV(SaveResults=false);
sm = iv.simulate(@(st, fs) model(st, fs, cellC));
fails = fails + check("unhealthy cell refused", contains(sm.stopReason, "Vrest") && isempty(iv.Sweeps), sm.stopReason);

%% a recent RC check skips the probe
iv = EPSmartIV(SaveResults=false, Recent=struct("Vrest", -0.070, "Rin", 200e6, "tau", 0.02, "Cm", 100e-12));
n = 0;
iv.simulate(@(st, fs) counted(st, fs, cellA));
fails = fails + check("RC check used", iv.Cell.source == "RC check" && n == 0, sprintf("%d probes", n));

%% a wrong Rin (too low) makes the first sweep overshoot: it re-plans
iv = EPSmartIV(SaveResults=false, Recent=struct("Vrest", -0.070, "Rin", 60e6, "tau", 0.02, "Cm", 100e-12));
iv.simulate(@(st, fs) model(st, fs, cellA));
sw = iv.Sweeps;
fprintf("overshoot: I %s\n           Vss %s\n", mat2str([sw.I]), mat2str(round([sw.Vss])));
fails = fails + check("overshoot re-planned", sw(2).Vss > -118 && sw(2).Vss < -100 && iv.DeltaPA >= 40, sprintf("2nd sweep %.0f mV, step %g pA", sw(2).Vss, iv.DeltaPA));

if fails, error("testSmartIV: %d check(s) failed", fails); end
fprintf("testSmartIV: PASS\n");

    function s = counted(st, fs, p)
        if st.info.kind == "probe", n = n + 1; end
        s = model(st, fs, p);
    end
end

function f = check(name, ok, detail)
if ok, fprintf("  ok    %s  %s\n", name, detail); f = 0;
else, fprintf("  FAIL  %s  %s\n", name, detail); f = 1; end
end

function s = model(st, fs, p)
% Integrate-and-fire with an Ih sag and spike-frequency adaptation.
% I in A; returns the grabber's struct (y in V, cmd in A).
I = st.I(:) * 1e12;                         % pA
I(end+1 : 2 + st.nPre + st.n) = 0;          % the recording goes on after the waveform
dt = 1000 / fs;                             % ms
n = numel(I);
V = zeros(n, 1);
v = p.EL; h = 1 / (1 + exp((v + 85) / 6)); w = 0; spk = [];
Eh = -30;
% hold the cell at rest without the step: bias Ih at rest so EL is the resting potential
ihRest = p.gh * h * (v - Eh);
for k = 1:n
    if ~isempty(spk)
        V(k) = spk(1); spk(1) = [];
        if isempty(spk), v = -58; end
        continue
    end
    hinf = 1 / (1 + exp((v + 85) / 6));
    h = h + dt / 60 * (hinf - h);
    ih = p.gh * h * (v - Eh) - ihRest;      % pA (nS x mV)
    dv = (-p.gL * (v - p.EL) - ih - w + I(k)) / p.C;   % mV/ms (pA / pF)
    v = v + dt * dv;
    w = w - dt / 150 * w;
    if v > p.Vth
        pk = 30 - max(0, I(k) - p.blockPA) * 0.25;
        if pk > p.Vth + 3
            spk = [linspace(v, pk, 4) linspace(pk - 15, -60, 6)];
            spk(1) = [];
            w = w + 40;
        else
            v = p.Vth;                      % blocked: sits depolarized
        end
    end
    V(k) = v;
end
V = V + 0.15 * randn(n, 1);
rows = 2 : 1 + st.nPre + st.n;
s = struct("channel", 1, "mode", "IC", "step", st.edge, "onset", 1000, "aligned", "model", "fs", fs, ...
    "units", "V", "y", V(rows) * 1e-3, "cmdUnits", "pA", "cmd", I(rows) * 1e-12, "info", st.info);
end

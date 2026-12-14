function r = analyzeTestPulse(y, fs, nPre, nStep, step, mode)
%ANALYZETESTPULSE Resistance and capacitance from one averaged test-pulse response.
%
%   r = analyzeTestPulse(I, fs, nPre, nStep, dV, "VC")   % I in A, dV in V
%   r = analyzeTestPulse(V, fs, nPre, nStep, dI, "IC")   % V in V, dI in A
%
%   y is the response with nPre baseline samples, then nStep samples of the
%   step (amplitude step), then anything after. fs is the sample rate.
%
%   Voltage clamp:
%     Rt = dV / dI_ss                 total: the pipette resistance in the bath,
%                                     the seal on cell contact, access + membrane in a cell
%     I0 = single exponential extrapolated to the step onset
%     Rs = dV / I0                    series (access) resistance
%     Rm = Rt - Rs                    membrane (input) resistance
%     Cm = tau * (Rs + Rm) / (Rs * Rm)
%     Cm_charge from the transient's charge, independent of the fit
%   Rs, Rm and Cm are NaN when there is no transient to fit (pipette in the
%   bath, or a seal): r.fitOK says whether they are meaningful.
%
%   Current clamp:
%     Rin = dV_ss / dI, tau from an exponential fit of the voltage onset,
%     Cm = tau / Rin, Vrest = baseline.
arguments
    y (:,1) double
    fs (1,1) double
    nPre (1,1) double
    nStep (1,1) double
    step (1,1) double
    mode (1,1) string = "VC"
end
base = mean(y(max(1, round(nPre*0.2)):nPre));
ss = mean(y(nPre + round(nStep*0.8) : nPre + nStep));
dy = ss - base;
seg = y(nPre+1 : nPre+nStep) - ss;          % relative to steady state
ts = (0:nStep-1)' / fs;

if mode == "IC"
    r = struct("mode", "IC", "Rin", dy / step, "Vrest", base, "dVss", dy, ...
        "tau", NaN, "Cm", NaN, "fitOK", false, "fitT", [], "fitY", []);
    [tau, a, i0, iEnd, ok] = fitDecay(seg, ts, fs);
    if ok && tau > 0
        r.tau = tau; r.Cm = tau / r.Rin; r.fitOK = r.Rin > 0;
        r.fitT = (nPre + (i0:iEnd)' - 1) / fs;
        r.fitY = a * exp(-ts(i0:iEnd) / tau) + ss;
    end
    return
end

Rt = step / dy;
r = struct("mode", "VC", "Rt", Rt, "Rs", NaN, "Rm", NaN, "Cm", NaN, "CmCharge", NaN, ...
    "tau", NaN, "Ihold", base, "dIss", dy, "Ipeak", NaN, "I0", NaN, ...
    "fitOK", false, "fitT", [], "fitY", []);
[~, pk] = max(abs(seg));
r.Ipeak = seg(pk);
% a cell's transient peaks well above the steady-state step; a pipette or a
% seal shows only the (compensated) pipette capacitance spike
if abs(seg(pk)) < 2 * abs(dy) || sign(seg(pk)) ~= sign(step), return; end
[tau, a, i0, iEnd, ok] = fitDecay(seg, ts, fs);
if ~ok, return; end
Rs = step / a;
Rm = Rt - Rs;
r.I0 = a; r.tau = tau; r.Rs = Rs; r.Rm = Rm;
r.Cm = tau * (Rs + Rm) / (Rs * Rm);
r.CmCharge = (sum(seg) / fs) * (Rs + Rm) / (step * Rm);
r.fitOK = Rs > 0 && Rm > 0 && tau > 0;
r.fitT = (nPre + (i0:iEnd)' - 1) / fs;
r.fitY = a * exp(-ts(i0:iEnd) / tau) + ss;
end

function [tau, a, i0, iEnd, ok] = fitDecay(y, t, fs)
% Single exponential a*exp(-t/tau) fitted from just after the peak (the
% amplifier's filter distorts the first samples) down to 2% of the peak.
tau = NaN; a = NaN; ok = false;
[~, pk] = max(abs(y));
i0 = pk + 2;
n = numel(y);
iEnd = i0;
if i0 >= n - 3, return; end
iEnd = find(abs(y(i0:end)) < 0.02 * abs(y(pk)), 1) + i0 - 1;
if isempty(iEnd) || iEnd - i0 < 4, iEnd = min(n, i0 + 50); end
tf = t(i0:iEnd); yf = y(i0:iEnd);
cost = @(p) sum((yf - p(1) * exp(-tf / p(2))).^2);
tau0 = max((tf(end) - tf(1)) / 3, 2 / fs);
p = fminsearch(cost, [y(pk) * exp(t(pk) / tau0), tau0], ...
    optimset("TolX", 1e-12, "TolFun", 1e-30, "MaxFunEvals", 4e4, "MaxIter", 2e4));
a = p(1); tau = p(2);
ok = isfinite(a) && isfinite(tau);
end

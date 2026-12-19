function [y, truth] = simSynapticTrace(fs, seconds, opts)
%SIMSYNAPTICTRACE A voltage-clamp current with spontaneous synaptic events, for tests.
%
%   [y, truth] = simSynapticTrace(10000, 60)        % pA, held at -70 mV
%   [y, truth] = simSynapticTrace(fs, s, HoldingMV=0, Seed=1)
%
%   Excitatory events (reversal 0 mV) and inhibitory ones (reversal ECl)
%   arrive as Poisson trains. Each is (1 - exp(-t/rise)) exp(-t/decay),
%   scaled to its peak conductance times the driving force, so at -70 mV
%   (with ECl -70) only EPSCs show and at 0 mV only IPSCs, outward. Peak
%   conductances are log-normal. Noise is white plus a little 50 Hz hum.
%   truth: index, kind ("E"/"I"), amplitude (pA, positive), the settings.
arguments
    fs (1,1) double
    seconds (1,1) double
    opts.HoldingMV (1,1) double = -70
    opts.ECl (1,1) double = -70
    opts.EHz (1,1) double = 4
    opts.IHz (1,1) double = 2
    opts.EnS (1,1) double = 0.25        % median peak conductance, nS (17.5 pA at -70 mV)
    opts.InS (1,1) double = 0.4
    opts.ERiseMs (1,1) double = 0.4
    opts.EDecayMs (1,1) double = 4
    opts.IRiseMs (1,1) double = 0.8
    opts.IDecayMs (1,1) double = 15
    opts.NoisePA (1,1) double = 2.5
    opts.HoldPA (1,1) double = -40      % holding current
    opts.Seed = []
end
if ~isempty(opts.Seed), rng(opts.Seed); end
N = round(fs * seconds);
y = zeros(N, 1);
truth = struct("index", zeros(0, 1), "kind", strings(0, 1), "amplitude", zeros(0, 1), "settings", opts);
kinds = ["E", "I"]; rate = [opts.EHz, opts.IHz]; g = [opts.EnS, opts.InS];
rise = [opts.ERiseMs, opts.IRiseMs]; dec = [opts.EDecayMs, opts.IDecayMs]; Erev = [0, opts.ECl];
for k = 1:2
    n = poissrnd_(rate(k) * seconds);
    if n == 0, continue; end
    idx = sort(randi(N, n, 1));
    t = (0:round(8 * dec(k) / 1000 * fs))' / fs * 1000;
    sh = (1 - exp(-t / rise(k))) .* exp(-t / dec(k)); sh = sh / max(sh);
    gk = g(k) * exp(0.4 * randn(n, 1));
    amp = gk * (opts.HoldingMV - Erev(k));         % pA (nS x mV)
    for j = 1:n
        r = idx(j) : min(N, idx(j) + numel(sh) - 1);
        y(r) = y(r) + amp(j) * sh(1:numel(r));
    end
    if abs(opts.HoldingMV - Erev(k)) > 1
        truth.index = [truth.index; idx]; truth.kind = [truth.kind; repmat(kinds(k), n, 1)];
        truth.amplitude = [truth.amplitude; abs(amp)];
    end
end
[truth.index, o] = sort(truth.index); truth.kind = truth.kind(o); truth.amplitude = truth.amplitude(o);
tt = (0:N - 1)' / fs;
y = y + opts.HoldPA + opts.NoisePA * randn(N, 1) + 0.5 * sin(2 * pi * 50 * tt);
end

function n = poissrnd_(lambda)
% Poisson count without the Statistics Toolbox
if lambda > 50, n = max(0, round(lambda + sqrt(lambda) * randn)); return; end
L = exp(-lambda); n = 0; p = rand;
while p > L, n = n + 1; p = p * rand; end
end

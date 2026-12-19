function s = simNeuron(st, fs, p)
%SIMNEURON A model neuron's response to one smart-run sweep, for tests and the simulated rig.
%
%   s = simNeuron(stim, fs, p)   % p: EL (mV), gL (nS), C (pF), gh (nS), Vth (mV), blockPA
%
%   Integrate-and-fire with an Ih sag, spike-frequency adaptation and
%   depolarization block. stim is an EPSmartRun stimulus (I in A); returns
%   the struct EPSweepGrabber would (y in V, cmd in A).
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

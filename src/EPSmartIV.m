classdef EPSmartIV < EPSmartRun
    %EPSMARTIV Smart IV in current clamp: from about -110 mV up to full spiking.
    %
    %   iv = EPSmartIV(Acquisition=acq, Amplifiers=amps, Channel=2, StepMV=10);
    %   iv.start();   % during a recording; feed it data with iv.addBlock
    %
    %   1. Measure the cell: a recent current-clamp RC check (Recent) or a
    %      probe of ProbePulses x ProbePA pulses gives Vrest, Rin, tau, Cm.
    %      The probe doubles its current (up to 200 pA) if the response is
    %      under 2 mV. With CheckHealth, it stops if Vrest > -40 mV or Rin is
    %      outside 20 MOhm - 5 GOhm.
    %   2. Plan: current per step = StepMV / Rin, rounded to 1, 2, 2.5 or 5 x
    %      10^n pA; the first sweep aims at LowestMV.
    %   3. Adapt: a more negative sweep if the first fell short of LowestMV
    %      (rectification); climbing below threshold, the next current comes
    %      from the local slope of the last two sweeps so Vm moves about
    %      StepMV each time (0.5 - 2 x the planned step); at the first spike,
    %      two sweeps bisect the rheobase (RefineRheobase); then fixed steps.
    %   4. Stop when the spike count hasn't risen for 2 sweeps (after at least
    %      MinSpikingSweeps spiking sweeps), drops 30% below its maximum or a
    %      spike peaks below -10 mV (depolarization block), after
    %      MaxSpikingSweeps spiking sweeps, at MaxPA, or if Vm passes -10 mV
    %      without a spike.
    %   Steps add to the amplifier's own holding current, which is never changed.
    %
    %   Sweeps holds each step's results (and its trace, for display); Summary
    %   the cell's numbers. Both are logged as "smart iv" events and saved
    %   to <recording>_iv<N>.json.

    properties
        StepMV (1,1) double {mustBePositive} = 10
        LowestMV (1,1) double = -110
        StepMs (1,1) double {mustBePositive} = 500
        PreMs (1,1) double {mustBePositive} = 100
        PostMs (1,1) double {mustBePositive} = 400
        Interval (1,1) double {mustBePositive} = 3        % s, sweep onset to onset
        MaxPA (1,1) double {mustBePositive} = 1000
        RefineRheobase (1,1) logical = true
        MinSpikingSweeps (1,1) double = 4
        MaxSpikingSweeps (1,1) double = 10
        ProbePA (1,1) double = -20
        ProbePulses (1,1) double = 5
        ProbeMs (1,1) double = 100
        Recent = []                % struct(Vrest (V), Rin (Ohm), tau (s), Cm (F)): skip the probe
        CheckHealth (1,1) logical = true
    end

    properties (SetAccess = private)
        Cell = []                  % Vrest (mV), Rin (MOhm), tau (ms), Cm (pF), source
        DeltaPA (1,1) double = NaN % planned current per step
        FirstPA (1,1) double = NaN
        Sweeps = struct([])
    end

    properties (Access = private)
        Probing = false
        ProbeNow (1,1) double = -20
        ProbeTries (1,1) double = 0
        BottomDone (1,1) logical = false
        BottomTries (1,1) double = 0
        Pointer (1,1) double = NaN % current the subthreshold climb has reached
        Refines (1,1) double = 0
    end

    methods
        function obj = EPSmartIV(opts)
            arguments
                opts.?EPSmartIV
            end
            obj.Kind = "iv";
            obj.RequiredMode = "IC";
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function s = progress(obj)
            s = obj.Message;
        end
    end

    methods (Access = protected)
        function begin(obj)
            obj.Cell = []; obj.Sweeps = struct([]); obj.DeltaPA = NaN; obj.FirstPA = NaN;
            obj.ProbeNow = obj.ProbePA; obj.ProbeTries = 0; obj.Probing = false;
            obj.BottomDone = false; obj.BottomTries = 0; obj.Pointer = NaN; obj.Refines = 0;
            if ~isempty(obj.Recent)
                r = obj.Recent;
                obj.Cell = struct("Vrest", r.Vrest * 1e3, "Rin", r.Rin / 1e6, "tau", r.tau * 1e3, ...
                    "Cm", r.Cm * 1e12, "source", "RC check");
                obj.checkCell();
                if obj.Fail == "", obj.plan(); end
            end
        end

        function d = startDetails(obj)
            d = struct("channel", obj.Channel, "stepMV", obj.StepMV, "lowestMV", obj.LowestMV, ...
                "stepMs", obj.StepMs, "interval", obj.Interval, "maxPA", obj.MaxPA);
            if ~isempty(obj.Cell), d.cell = obj.Cell; d.deltaPA = obj.DeltaPA; d.firstPA = obj.FirstPA; end
        end

        function [stim, reason] = decide(obj)
            stim = []; reason = "";
            if obj.Fail ~= "", reason = obj.Fail; return; end
            if isempty(obj.Cell)
                obj.setMessage(sprintf("IV ch%d: measuring the cell (%g pA probe)", obj.Channel, obj.ProbeNow));
                stim = obj.probeStim(); return
            end
            sw = obj.Sweeps;
            if isempty(sw)
                stim = obj.ivStim(obj.FirstPA, "first"); return
            end
            I = [sw.I];
            n = [sw.nSpikes];
            % 1. reach the bottom
            if ~obj.BottomDone
                if numel(sw) == 1 && sw(1).nSpikes == 0 && sw(1).I < 0
                    % the first big step measures Rin better than the probe: re-plan from it
                    f = sw(1);
                    R = (f.Vss - obj.Cell.Vrest) / f.I;                         % mV/pA
                    if R > 0
                        obj.Cell.RinFirstSweep = R * 1000;
                        if R * 1000 > 1.25 * obj.Cell.Rin             % more resistive than measured (lower Rin is just rectification)
                            obj.DeltaPA = niceRound(obj.StepMV / R);
                        end
                        if f.Vss < obj.LowestMV - obj.StepMV / 2             % overshot: start the climb where -110 should be
                            Inew = round(((obj.LowestMV - obj.Cell.Vrest) / R) / obj.DeltaPA) * obj.DeltaPA;
                            if Inew > f.I && Inew < 0
                                obj.BottomDone = true; obj.Pointer = Inew;
                                stim = obj.ivStim(Inew, "bottom"); return
                            end
                        end
                    end
                end
                [~, k] = min(I); lo = sw(k);
                if lo.Vss > obj.LowestMV + obj.StepMV / 2 && lo.I > -obj.MaxPA && obj.BottomTries < 3 && lo.nSpikes == 0 && lo.I < 0
                    R = (lo.Vss - obj.Cell.Vrest) / lo.I;                       % mV/pA
                    if ~(R > 0), R = obj.Cell.Rin / 1000; end
                    Inew = floor(((obj.LowestMV - obj.Cell.Vrest) / R) / obj.DeltaPA) * obj.DeltaPA;
                    Inew = max(-obj.MaxPA, min(Inew, lo.I - obj.DeltaPA));
                    if Inew < lo.I
                        obj.BottomTries = obj.BottomTries + 1;
                        stim = obj.ivStim(Inew, "bottom"); return
                    end
                end
                obj.BottomDone = true;
                obj.Pointer = min(I);
            end
            % 2. climb below threshold
            if ~any(n > 0)
                cur = sw(find(I == obj.Pointer, 1));
                if ~isempty(cur) && cur.Vss > -10
                    reason = "Vm passed -10 mV without a spike"; return
                end
                dI = obj.DeltaPA;
                ok = sw([sw.nSpikes] == 0 & [sw.purpose] ~= "refine");
                if numel(ok) >= 2
                    [~, o] = sort(abs([ok.I] - obj.Pointer)); a = ok(o(1)); b = ok(o(2));   % the two nearest the pointer
                    R = (b.Vss - a.Vss) / (b.I - a.I);                          % mV/pA
                    if R > 0, dI = obj.StepMV / R; end
                    dI = max(0.5 * obj.DeltaPA, min(2 * obj.DeltaPA, dI));
                    dI = max(1, round(dI));
                end
                nxt = obj.Pointer + dI;
                near = I(I > obj.Pointer & I < nxt + 0.5 * dI);
                if ~isempty(near)                          % already played (the first sweep): use it as the next point
                    obj.Pointer = min(near);
                    [stim, reason] = obj.decide(); return
                end
                if nxt > obj.MaxPA, reason = sprintf("reached %g pA without a spike", obj.MaxPA); return; end
                obj.Pointer = nxt;
                stim = obj.ivStim(nxt, "sub"); return
            end
            % 3. rheobase
            lowSpk = min(I(n > 0));
            highNo = max(I(n == 0 & I < lowSpk));
            if obj.RefineRheobase && obj.Refines < 2 && ~isempty(highNo) && lowSpk - highNo > 2
                obj.Refines = obj.Refines + 1;
                stim = obj.ivStim(round((lowSpk + highNo) / 2), "refine"); return
            end
            % 4. climb, spiking
            climb = sw([sw.purpose] ~= "refine");
            firstSpk = min([climb([climb.nSpikes] > 0).I]);
            S = climb([climb.I] >= firstSpk);
            [~, o] = sort([S.I]); S = S(o);
            c = [S.nSpikes];
            last = S(end);
            if numel(S) >= 2 && ((last.nSpikes < 0.7 * max(c) && max(c) - last.nSpikes >= 2) || any(last.peak < -10))
                reason = "depolarization block"; return
            end
            iMax = find(c == max(c), 1);
            if numel(S) >= obj.MinSpikingSweeps && numel(S) - iMax >= 2
                reason = "full spiking: the spike count stopped rising"; return
            end
            if numel(S) >= obj.MaxSpikingSweeps
                reason = sprintf("%d spiking sweeps", obj.MaxSpikingSweeps); return
            end
            nxt = max(I) + obj.DeltaPA;
            if nxt > obj.MaxPA, reason = sprintf("reached the %g pA limit", obj.MaxPA); return; end
            stim = obj.ivStim(nxt, "spiking");
        end

        function d = analyseSweep(obj, s, info)
            if info.kind == "probe", d = obj.analyseProbe(s, info); return; end
            fs = s.fs;
            v = s.y * 1e3;                                       % mV
            nPre = round(obj.PreMs / 1000 * fs); nStep = round(obj.StepMs / 1000 * fs);
            st = nPre + (1:nStep);
            post = nPre + nStep + 1 : numel(v);
            base = mean(v(max(1, round(nPre * 0.2)):nPre));
            sp = detectSpikes(v(st), fs);
            tail = st(round(0.8 * nStep) + 1 : end);
            if sp.n > 0, vss = median(v(tail)); else, vss = mean(v(tail)); end
            early = st(1 : min(nStep, round(0.15 * fs)));
            vs = movmean(v, max(1, round(1e-3 * fs)));
            if info.I < 0, vpk = min(vs(early)); else, vpk = max(vs(early)); end
            sag = NaN;
            if info.I < 0 && sp.n == 0 && vpk < base, sag = (vpk - vss) / (vpk - base); end
            reb = 0;
            if ~isempty(post), q = detectSpikes(v(post), fs); reb = q.n; end
            imeas = NaN;
            if ~isempty(s.cmd)
                ic = s.cmd * 1e12;
                imeas = mean(ic(st(round(0.2 * nStep):end))) - mean(ic(1:nPre));
            end
            r = struct("I", info.I, "purpose", string(info.purpose), "Imeas", imeas, "base", base, "Vss", vss, ...
                "Vpeak", vpk, "sag", sag, "nSpikes", sp.n, "rate", sp.n / (obj.StepMs / 1000), ...
                "latency", NaN, "threshold", NaN, "peak", sp.peak', "amplitude", NaN, "halfWidth", NaN, ...
                "ahp", NaN, "adaptation", NaN, "rebound", reb, "onset", s.onset, ...
                "t", ((1:numel(v))' - nPre - 1) / fs * 1000, "v", v);
            if sp.n > 0
                r.latency = sp.time(1) * 1000; r.threshold = sp.threshold(1); r.amplitude = sp.amplitude(1);
                r.halfWidth = sp.halfWidth(1); r.ahp = sp.ahp(1);
            end
            if sp.n >= 3, isi = diff(sp.time); r.adaptation = isi(end) / isi(1); end
            if isempty(obj.Sweeps), obj.Sweeps = r; else, obj.Sweeps(end+1) = r; end
            obj.setMessage(sprintf("IV ch%d: sweep %d, %+g pA: Vss %.0f mV, %d spike%s (%s)", obj.Channel, ...
                numel(obj.Sweeps), info.I, vss, sp.n, plural(sp.n), info.purpose));
            d = rmfield(r, ["t", "v"]);
        end

        function s = summarize(obj)
            s = struct("channel", obj.Channel, "stepMV", obj.StepMV, "lowestMV", obj.LowestMV, ...
                "stepMs", obj.StepMs, "cell", obj.Cell, "deltaPA", obj.DeltaPA, "firstPA", obj.FirstPA);
            sw = obj.Sweeps;
            s.nSweeps = numel(sw);
            if isempty(sw), return; end
            [~, o] = sort([sw.I]); sw = sw(o);
            I = [sw.I]; n = [sw.nSpikes];
            [~, k] = min(I);
            s.sagRatio = sw(k).sag; s.sagAtPA = I(k); s.sagPeakMV = sw(k).Vpeak; s.sagSteadyMV = sw(k).Vss;
            s.rheobasePA = NaN; s.rheobaseBracketPA = [NaN NaN];
            s.threshold = NaN; s.apAmplitude = NaN; s.apHalfWidth = NaN; s.ahp = NaN; s.firstLatency = NaN;
            s.maxRateHz = 0; s.maxRateAtPA = NaN; s.adaptation = NaN;
            if any(n > 0)
                j = find(n > 0, 1);
                s.rheobasePA = I(j);
                hb = max(I(n == 0 & I < I(j)));
                if isempty(hb), hb = NaN; end
                s.rheobaseBracketPA = [hb I(j)];
                f = sw(j);
                s.threshold = f.threshold; s.apAmplitude = f.amplitude; s.apHalfWidth = f.halfWidth;
                s.ahp = f.ahp; s.firstLatency = f.latency;
                [m, jm] = max([sw.rate]);
                s.maxRateHz = m; s.maxRateAtPA = I(jm); s.adaptation = sw(jm).adaptation;
            end
            s.iv = struct("I", I, "Imeas", [sw.Imeas], "Vss", [sw.Vss], "Vpeak", [sw.Vpeak], ...
                "nSpikes", n, "rate", [sw.rate], "onset", [sw.onset]);
        end
    end

    methods (Access = private)
        function st = ivStim(obj, I, purpose)
            fs = obj.rate();
            nPre = round(obj.PreMs / 1000 * fs); nStep = round(obj.StepMs / 1000 * fs);
            nPost = round(obj.PostMs / 1000 * fs);
            w = zeros(1 + nPre + nStep + nPost + 1, 1);
            w(nPre + 2 : nPre + 1 + nStep) = I * 1e-12;
            st = struct("I", w, "nPre", nPre, "n", nStep + nPost, "edge", I * 1e-12, ...
                "interval", obj.Interval, "label", "", ...
                "info", struct("kind", "iv", "I", I, "purpose", purpose));
            obj.setMessage(sprintf("IV ch%d: sweep %d, %+g pA (%s)", obj.Channel, numel(obj.Sweeps) + 1, I, purpose));
        end

        function st = probeStim(obj)
            fs = obj.rate();
            nP = round(obj.ProbeMs / 1000 * fs); cyc = 3 * nP;
            w = zeros(cyc * obj.ProbePulses + 2, 1);
            for k = 1:obj.ProbePulses
                i0 = 1 + (k - 1) * cyc + nP;
                w(i0 + 1 : i0 + nP) = obj.ProbeNow * 1e-12;
            end
            obj.Probing = true;
            st = struct("I", w, "nPre", nP, "n", cyc * obj.ProbePulses, "edge", obj.ProbeNow * 1e-12, ...
                "interval", cyc * obj.ProbePulses / fs + 1, "label", "", ...
                "info", struct("kind", "probe", "I", obj.ProbeNow, "purpose", "probe"));
        end

        function d = analyseProbe(obj, s, info)
            fs = s.fs;
            nP = round(obj.ProbeMs / 1000 * fs); cyc = 3 * nP;
            segs = reshape(s.y(1 : cyc * obj.ProbePulses), cyc, obj.ProbePulses);
            avg = mean(segs, 2);
            a = analyzeTestPulse(avg, fs, nP, nP, info.I * 1e-12, "IC");
            obj.ProbeTries = obj.ProbeTries + 1;
            d = struct("probePA", info.I, "Vrest", a.Vrest * 1e3, "Rin", a.Rin / 1e6, "dVss", a.dVss * 1e3, ...
                "tau", a.tau * 1e3, "Cm", a.Cm * 1e12);
            if abs(a.dVss) < 2e-3 && abs(obj.ProbeNow) < 200 && obj.ProbeTries < 5
                obj.ProbeNow = sign(obj.ProbeNow) * min(200, 2 * abs(obj.ProbeNow));
                obj.setMessage(sprintf("IV ch%d: probe response %.1f mV, trying %g pA", obj.Channel, a.dVss * 1e3, obj.ProbeNow));
                return
            end
            obj.Cell = struct("Vrest", a.Vrest * 1e3, "Rin", a.Rin / 1e6, "tau", a.tau * 1e3, ...
                "Cm", a.Cm * 1e12, "source", "probe");
            obj.checkCell();
            if obj.Fail == "", obj.plan(); end
        end

        function checkCell(obj)
            c = obj.Cell;
            if ~(c.Rin > 0)
                obj.Fail = sprintf("no input resistance measured (Rin %.0f MΩ)", c.Rin); return
            end
            if ~obj.CheckHealth, return; end
            if c.Vrest > -40
                obj.Fail = sprintf("Vrest is %.0f mV, above -40 mV: an unhealthy cell, or check the bridge and bias", c.Vrest);
            elseif c.Rin < 20 || c.Rin > 5000
                obj.Fail = sprintf("Rin is %.0f MΩ, outside 20 MΩ - 5 GΩ: no cell?", c.Rin);
            end
        end

        function plan(obj)
            c = obj.Cell;
            obj.DeltaPA = niceRound(obj.StepMV / c.Rin * 1000);         % mV / MOhm = nA -> pA
            first = round(((obj.LowestMV - c.Vrest) / c.Rin * 1000) / obj.DeltaPA) * obj.DeltaPA;
            if first >= 0, first = -obj.DeltaPA; end
            obj.FirstPA = max(-obj.MaxPA, first);
            obj.setMessage(sprintf("IV ch%d: Vrest %.0f mV, Rin %.0f MΩ -> %g pA steps from %+g pA", obj.Channel, ...
                c.Vrest, c.Rin, obj.DeltaPA, obj.FirstPA));
        end

        function fs = rate(obj)
            fs = 10000;
            if ~isempty(obj.Acquisition), fs = obj.Acquisition.Rate; end
        end
    end
end

function x = niceRound(v)
% nearest of 1, 2, 2.5, 5 x 10^n (on a log scale)
if ~(v > 0), x = 1; return; end
e = floor(log10(v));
c = [1 2 2.5 5 10] * 10^e;
[~, k] = min(abs(log(c / v)));
x = max(1, c(k));
end

function s = plural(n)
if n == 1, s = ""; else, s = "s"; end
end

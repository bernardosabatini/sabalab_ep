classdef EPPattern
    %EPPATTERN Output patterns: named sums of pulse trains, and the waveforms they make.
    %
    %   p = EPPattern.new("IV step", "pA");
    %   p.trains = EPPattern.train(Delay=50, Width=500, Amplitude=-100);
    %   p.trains(2) = EPPattern.train(Delay=100, Number=5, Period=20, Width=2, Amplitude=200);
    %   [y, t] = EPPattern.build(p, 10000);      % y in the pattern's units, t in s
    %
    %   A train (times in ms, amplitudes in the pattern's units):
    %     delay      from sweep start to the first pulse onset
    %     number     pulses
    %     period     from one pulse onset to the next
    %     width      per pulse; must be under the period when number > 1
    %     amplitude  of the first pulse
    %     step       added to the amplitude at each later pulse
    %     shape      "square", "ramp up" (0 -> amplitude over the width) or
    %                "ramp down" (amplitude -> 0)
    %   A pattern:
    %     name, units ("mV" / "pA" for an amplifier command, "V" or a custom
    %     unit for other analog outputs, "TTL" for a digital line), baseline
    %     (level between pulses, analog only), length (ms; 0 = last pulse end
    %     + 10 ms) and trains. Analog patterns add their trains; TTL patterns
    %     OR them (a line is high wherever any train has a pulse; amplitude,
    %     step and shape are ignored).

    properties (Constant)
        Shapes = ["square", "ramp up", "ramp down"]
        TrainFields = ["delay", "number", "period", "width", "amplitude", "step", "shape"]
        ChangeFields = ["amplitude", "step", "width", "number", "delay", "period"]
        TailMs = 10                     % automatic length: last pulse end + this
    end

    methods (Static)
        function p = new(name, units)
            %NEW A pattern with one train.
            arguments
                name (1,1) string = "pattern"
                units (1,1) string = "mV"
            end
            p = struct("name", name, "units", units, "baseline", 0, "length", 0, ...
                "trains", EPPattern.train());
        end

        function p = none()
            %NONE An empty pattern array (0 x 0).
            p = EPPattern.new("x");
            p = p([]);
        end

        function t = train(opts)
            %TRAIN One train; defaults: a single 10 ms pulse at 10 ms.
            arguments
                opts.Delay (1,1) double = 10
                opts.Number (1,1) double = 1
                opts.Period (1,1) double = 100
                opts.Width (1,1) double = 10
                opts.Amplitude (1,1) double = 0
                opts.Step (1,1) double = 0
                opts.Shape (1,1) string = "square"
            end
            t = struct("delay", opts.Delay, "number", opts.Number, "period", opts.Period, ...
                "width", opts.Width, "amplitude", opts.Amplitude, "step", opts.Step, "shape", opts.Shape);
        end

        function tf = isDigital(p)
            tf = upper(p.units) == "TTL";
        end

        function ms = lengthMs(p)
            %LENGTHMS The pattern's length: its own, or last pulse end + TailMs.
            if p.length > 0, ms = p.length; return; end
            ms = 0;
            for t = p.trains(:)'
                if t.number < 1, continue; end
                ms = max(ms, t.delay + (t.number - 1) * t.period + t.width);
            end
            ms = ms + EPPattern.TailMs;
        end

        function [y, t] = build(p, rate, nScans)
            %BUILD The pattern as a column (its units; TTL as 0/1), sampled at rate.
            %   nScans pads with the baseline (or cuts) to that many samples.
            %   The first sample is always at the baseline.
            arguments
                p (1,1) struct
                rate (1,1) double {mustBePositive}
                nScans (1,1) double = NaN
            end
            n = EPPattern.scans(p, rate);
            if ~isnan(nScans), n = nScans; end
            digital = EPPattern.isDigital(p);
            pulses = zeros(n, 1);
            for tr = p.trains(:)'
                for k = 1:round(tr.number)
                    i0 = round((tr.delay + (k - 1) * tr.period) * rate / 1000) + 2;   % +2: sample 1 stays at baseline
                    nw = max(1, round(tr.width * rate / 1000));
                    idx = i0 : i0 + nw - 1;
                    keep = idx >= 1 & idx <= n;
                    if ~any(keep), continue; end
                    if digital
                        pulses(idx(keep)) = 1;
                        continue
                    end
                    a = tr.amplitude + (k - 1) * tr.step;
                    switch tr.shape
                        case "ramp up",   s = (1:nw)' / nw;
                        case "ramp down", s = (nw:-1:1)' / nw;
                        otherwise,        s = ones(nw, 1);
                    end
                    pulses(idx(keep)) = pulses(idx(keep)) + a * s(keep);
                end
            end
            if digital, y = pulses; else, y = p.baseline + pulses; end
            t = (0:n-1)' / rate;
        end

        function n = scans(p, rate)
            %SCANS Samples in the pattern: its length plus the leading baseline sample.
            n = round(EPPattern.lengthMs(p) * rate / 1000) + 2;
        end

        function p = change(p, train, field, delta)
            %CHANGE Add delta to one field of one train (number is rounded).
            if train < 1 || train > numel(p.trains)
                error("EPPattern:train", "Pattern %s has no train %d.", p.name, train);
            end
            field = lower(string(field));
            if ~ismember(field, EPPattern.ChangeFields)
                error("EPPattern:field", "Cannot change %s (one of %s).", field, strjoin(EPPattern.ChangeFields, ", "));
            end
            v = p.trains(train).(field) + delta;
            if field == "number", v = max(0, round(v)); end
            p.trains(train).(field) = v;
        end

        function [errs, warns] = validate(p)
            %VALIDATE Problems with one pattern: errors block playing it.
            errs = strings(0, 1); warns = strings(0, 1);
            pre = "pattern " + p.name + ": ";
            if strtrim(p.name) == "", errs(end+1, 1) = "a pattern has no name"; end
            if strtrim(p.units) == "", errs(end+1, 1) = pre + "no units"; end
            if isempty(p.trains), warns(end+1, 1) = pre + "no trains (baseline only)"; end
            for k = 1:numel(p.trains)
                t = p.trains(k);
                w = pre + "train " + k + ": ";
                if ~ismember(t.shape, EPPattern.Shapes), errs(end+1, 1) = w + "unknown shape " + t.shape; end %#ok<AGROW>
                if t.delay < 0, errs(end+1, 1) = w + "delay is negative"; end %#ok<AGROW>
                if t.number < 0 || t.number ~= round(t.number), errs(end+1, 1) = w + "number must be a whole number >= 0"; end %#ok<AGROW>
                if t.width <= 0, errs(end+1, 1) = w + "width must be > 0"; end %#ok<AGROW>
                if t.number > 1 && t.width >= t.period
                    errs(end+1, 1) = w + sprintf("width (%g ms) must be under the period (%g ms)", t.width, t.period); %#ok<AGROW>
                end
                if t.number > 1 && t.period <= 0, errs(end+1, 1) = w + "period must be > 0"; end %#ok<AGROW>
                if p.length > 0 && t.number >= 1 && t.delay + (t.number - 1) * t.period + t.width > p.length
                    warns(end+1, 1) = w + "runs past the pattern's length and is cut"; %#ok<AGROW>
                end
            end
            if p.length < 0, errs(end+1, 1) = pre + "length is negative"; end
            if EPPattern.isDigital(p) && p.baseline ~= 0, warns(end+1, 1) = pre + "baseline is ignored for TTL"; end
        end

        function s = describe(p, rate)
            %DESCRIBE One line: length, peak and range, for the editor.
            if nargin < 2, rate = 10000; end
            y = EPPattern.build(p, rate);
            if EPPattern.isDigital(p)
                s = sprintf("%g ms, %d pulse(s), high %.1f ms in all", EPPattern.lengthMs(p), ...
                    sum(diff([0; y]) > 0), sum(y) / rate * 1e3);
            else
                s = sprintf("%g ms, from %.4g to %.4g %s", EPPattern.lengthMs(p), min(y), max(y), p.units);
            end
        end

        function p = fromStruct(s)
            %FROMSTRUCT A pattern from decoded JSON, with defaults for missing fields.
            d = EPPattern.new("", "mV");
            p = d;
            for f = ["name", "units"], if isfield(s, f), p.(f) = string(s.(f)); end, end
            for f = ["baseline", "length"], if isfield(s, f) && ~isempty(s.(f)), p.(f) = double(s.(f)); end, end
            p.trains = p.trains([]);
            if isfield(s, "trains") && ~isempty(s.trains)
                tr = s.trains; if ~iscell(tr), tr = num2cell(tr); end
                for k = 1:numel(tr)
                    t = EPPattern.train();
                    for f = EPPattern.TrainFields
                        if ~isfield(tr{k}, f) || isempty(tr{k}.(f)), continue; end
                        if f == "shape", t.(f) = string(tr{k}.(f)); else, t.(f) = double(tr{k}.(f)); end
                    end
                    p.trains(end+1) = t;
                end
            end
        end
    end
end

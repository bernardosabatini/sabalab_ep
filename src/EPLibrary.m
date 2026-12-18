classdef EPLibrary < handle
    %EPLIBRARY Patterns, sweeps and protocols, loaded from and saved to one JSON file.
    %
    %   lib = EPLibrary();                 % the default file (config/protocols.json) if it exists, else the examples
    %   lib = EPLibrary("C:\rigs\mine.json");
    %   lib = EPLibrary("empty");  lib = EPLibrary("example");
    %   lib.save();  lib.save(file);
    %
    %   Pattern  a named sum of trains (EPPattern).
    %   Sweep    the patterns that start together, one per named output:
    %            s.name, s.outputs = struct("output", "ch1 command", "pattern", "IV step")
    %   Protocol an ordered list of steps; each plays one sweep repeats times,
    %            interval s from one sweep start to the next, and can change one
    %            field of one train of one of the sweep's patterns by a fixed
    %            step on each repeat (an I-V or F-I family):
    %            st.sweep, st.repeats, st.interval,
    %            st.change = struct("pattern", "IV step", "train", 1, "field", "amplitude", "step", 25)
    %            (change.pattern "" = none). After a step's last sweep, the
    %            next step's first sweep starts that step's interval later.
    %   Outputs are referred to by name (rigOutputs), so a library works on
    %   any rig with outputs of those names.

    properties
        Patterns = EPPattern.none()
        Sweeps = struct("name", {}, "outputs", {})
        Protocols = struct("name", {}, "steps", {})
        File (1,1) string = ""
        Dirty (1,1) logical = false
    end

    methods
        function obj = EPLibrary(file)
            arguments
                file (1,1) string = ""
            end
            obj.Patterns = EPPattern.none();
            if file == "empty", return; end
            if file == "" && ~isfile(EPLibrary.defaultFile()), file = "example"; end
            if file == "example", obj.fillExample(); return; end
            if file == "", file = EPLibrary.defaultFile(); end
            obj.load(file);
        end

        function load(obj, file)
            s = jsondecode(fileread(file));
            obj.Patterns = obj.Patterns([]); obj.Sweeps = obj.Sweeps([]); obj.Protocols = obj.Protocols([]);
            for x = cells(field(s, "patterns")), obj.Patterns(end+1) = EPPattern.fromStruct(x{1}); end
            for x = cells(field(s, "sweeps"))
                sw = EPLibrary.newSweep(string(field(x{1}, "name", "")));
                for o = cells(field(x{1}, "outputs"))
                    sw.outputs(end+1) = struct("output", string(field(o{1}, "output", "")), ...
                        "pattern", string(field(o{1}, "pattern", "")));
                end
                obj.Sweeps(end+1) = sw;
            end
            for x = cells(field(s, "protocols"))
                pr = EPLibrary.newProtocol(string(field(x{1}, "name", "")));
                for st = cells(field(x{1}, "steps"))
                    e = EPLibrary.newStep(string(field(st{1}, "sweep", "")));
                    e.repeats = double(field(st{1}, "repeats", 1));
                    e.interval = double(field(st{1}, "interval", 5));
                    ch = field(st{1}, "change", []);
                    if isstruct(ch)
                        e.change = struct("pattern", string(field(ch, "pattern", "")), "train", double(field(ch, "train", 1)), ...
                            "field", string(field(ch, "field", "amplitude")), "step", double(field(ch, "step", 0)));
                    end
                    pr.steps(end+1) = e;
                end
                obj.Protocols(end+1) = pr;
            end
            obj.File = string(file);
            obj.Dirty = false;
        end

        function save(obj, file)
            if nargin < 2 || file == "", file = obj.File; end
            if file == "", file = EPLibrary.defaultFile(); end
            s.format = "sabalab_ep protocols";
            s.formatVersion = 1;
            s.saved = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss"));
            s.patterns = arrayfun(@(p) struct("name", p.name, "units", p.units, "baseline", p.baseline, ...
                "length", p.length, "trains", {num2cell(p.trains)}), obj.Patterns, UniformOutput=false);
            s.sweeps = arrayfun(@(w) struct("name", w.name, "outputs", {num2cell(w.outputs)}), obj.Sweeps, UniformOutput=false);
            s.protocols = arrayfun(@(p) struct("name", p.name, "steps", {num2cell(p.steps)}), obj.Protocols, UniformOutput=false);
            folder = fileparts(file);
            if folder ~= "" && ~isfolder(folder), mkdir(folder); end
            fid = fopen(file, "w");
            if fid < 0, error("EPLibrary:open", "Cannot write %s", file); end
            fprintf(fid, "%s\n", jsonencode(s, PrettyPrint=true));
            fclose(fid);
            obj.File = string(file);
            obj.Dirty = false;
        end

        %% lookup
        function n = names(obj, kind)
            %NAMES "patterns", "sweeps" or "protocols".
            switch kind
                case "patterns",  n = [string.empty obj.Patterns.name];
                case "sweeps",    n = [string.empty obj.Sweeps.name];
                case "protocols", n = [string.empty obj.Protocols.name];
            end
        end

        function p = pattern(obj, name)
            k = find(obj.names("patterns") == name, 1);
            if isempty(k), error("EPLibrary:pattern", "No pattern named %s.", name); end
            p = obj.Patterns(k);
        end

        function s = sweep(obj, name)
            k = find(obj.names("sweeps") == name, 1);
            if isempty(k), error("EPLibrary:sweep", "No sweep named %s.", name); end
            s = obj.Sweeps(k);
        end

        function p = protocol(obj, name)
            k = find(obj.names("protocols") == name, 1);
            if isempty(k), error("EPLibrary:protocol", "No protocol named %s.", name); end
            p = obj.Protocols(k);
        end

        %% editing
        function put(obj, kind, item, oldName)
            %PUT Add or replace an item ("patterns", "sweeps", "protocols"). With
            %   oldName, replaces that item and renames references to it.
            if nargin < 4, oldName = item.name; end
            prop = propOf(kind);
            list = obj.(prop);
            k = find([string.empty list.name] == oldName, 1);
            if isempty(k), k = numel(list) + 1; end
            clash = find([string.empty list.name] == item.name);
            if any(clash ~= k), error("EPLibrary:name", "There is already a %s named %s.", extractBefore(kind, strlength(kind)), item.name); end
            list(k) = item;
            obj.(prop) = list;
            if oldName ~= item.name, obj.rename(kind, oldName, item.name); end
            obj.Dirty = true;
        end

        function remove(obj, kind, name)
            prop = propOf(kind);
            list = obj.(prop);
            list([string.empty list.name] == name) = [];
            obj.(prop) = list;
            obj.Dirty = true;
        end

        function name = uniqueName(obj, kind, base)
            name = base; k = 1;
            while ismember(name, obj.names(kind)), k = k + 1; name = base + " " + k; end
        end

        %% building sweeps
        function [Y, outs, rate] = sweepValues(obj, sweepName, rate, patch)
            %SWEEPVALUES One sweep's patterns, sampled: Y is nScans x nOutputs in
            %   each pattern's units; outs(k) has output, pattern, units.
            %   patch (optional) replaces patterns by name: a struct array of patterns.
            arguments
                obj
                sweepName (1,1) string
                rate (1,1) double
                patch = []
            end
            sw = obj.sweep(sweepName);
            outs = struct("output", {}, "pattern", {}, "units", {});
            pats = EPPattern.none();
            for o = sw.outputs(:)'
                if o.pattern == "" || o.output == "", continue; end
                p = obj.pattern(o.pattern);
                if ~isempty(patch)
                    j = find([patch.name] == p.name, 1);
                    if ~isempty(j), p = patch(j); end
                end
                pats(end+1) = p; %#ok<AGROW>
                outs(end+1) = struct("output", o.output, "pattern", p.name, "units", p.units); %#ok<AGROW>
            end
            n = 2;
            for p = pats, n = max(n, EPPattern.scans(p, rate)); end
            Y = zeros(n, numel(pats));
            for k = 1:numel(pats), Y(:, k) = EPPattern.build(pats(k), rate, n); end
        end

        function plan = plan(obj, protocolName)
            %PLAN Every sweep a protocol plays, in order: step, repeat, sweep,
            %   start (s from the protocol start), the changed pattern (if any)
            %   and the changed field's value.
            pr = obj.protocol(protocolName);
            plan = struct("step", {}, "repeat", {}, "sweep", {}, "start", {}, "interval", {}, ...
                "patch", {}, "change", {}, "value", {});
            t = 0;
            for s = 1:numel(pr.steps)
                st = pr.steps(s);
                for r = 1:st.repeats
                    patch = []; value = NaN; ch = st.change;
                    if ch.pattern ~= ""
                        p = EPPattern.change(obj.pattern(ch.pattern), ch.train, ch.field, (r - 1) * ch.step);
                        patch = p; value = p.trains(ch.train).(ch.field);
                    end
                    plan(end+1) = struct("step", s, "repeat", r, "sweep", st.sweep, "start", t, ...
                        "interval", st.interval, "patch", patch, "change", ch, "value", value); %#ok<AGROW>
                    t = t + st.interval;
                end
            end
        end

        function [errs, warns] = check(obj, outputs)
            %CHECK Problems across the library; outputs (rigOutputs) to check names and units.
            errs = strings(0, 1); warns = strings(0, 1);
            if nargin < 2, outputs = []; end
            for kind = ["patterns", "sweeps", "protocols"]
                n = obj.names(kind);
                [u, ~, j] = unique(n);
                for d = find(accumarray(j(:), 1, [numel(u) 1])' > 1), errs(end+1, 1) = kind + ": two named " + u(d); end %#ok<AGROW>
            end
            for p = obj.Patterns
                [e, w] = EPPattern.validate(p); errs = [errs; e]; warns = [warns; w]; %#ok<AGROW>
            end
            for s = obj.Sweeps
                [e, w] = obj.checkSweep(s, outputs); errs = [errs; e]; warns = [warns; w]; %#ok<AGROW>
            end
            for p = obj.Protocols
                [e, w] = obj.checkProtocol(p); errs = [errs; e]; warns = [warns; w]; %#ok<AGROW>
            end
        end

        function [errs, warns] = checkSweep(obj, s, outputs)
            errs = strings(0, 1); warns = strings(0, 1);
            pre = "sweep " + s.name + ": ";
            o = s.outputs([s.outputs.pattern] ~= "");
            if isempty(o), warns(end+1, 1) = pre + "no patterns"; end
            [u, ~, j] = unique([string.empty o.output]);
            for d = find(accumarray(j(:), 1, [numel(u) 1])' > 1), errs(end+1, 1) = pre + "two patterns on " + u(d); end %#ok<AGROW>
            for x = o(:)'
                if ~ismember(x.pattern, obj.names("patterns")), errs(end+1, 1) = pre + "no pattern named " + x.pattern; continue; end %#ok<AGROW>
                if isempty(outputs), continue; end
                k = find([outputs.name] == x.output, 1);
                if isempty(k), warns(end+1, 1) = pre + "this rig has no output named " + x.output; continue; end %#ok<AGROW>
                p = obj.pattern(x.pattern);
                if ~unitsFit(p.units, outputs(k))
                    errs(end+1, 1) = pre + sprintf("%s is in %s, but %s takes %s", p.name, p.units, x.output, ...
                        strjoin(EPLibrary.unitsFor(outputs(k)), " or ")); %#ok<AGROW>
                end
            end
        end

        function [errs, warns] = checkProtocol(obj, p)
            errs = strings(0, 1); warns = strings(0, 1);
            pre = "protocol " + p.name + ": ";
            if isempty(p.steps), warns(end+1, 1) = pre + "no steps"; end
            for k = 1:numel(p.steps)
                st = p.steps(k); w = pre + "step " + k + ": ";
                if ~ismember(st.sweep, obj.names("sweeps")), errs(end+1, 1) = w + "no sweep named " + st.sweep; continue; end %#ok<AGROW>
                if st.repeats < 1 || st.repeats ~= round(st.repeats), errs(end+1, 1) = w + "repeats must be a whole number >= 1"; end %#ok<AGROW>
                if st.interval <= 0, errs(end+1, 1) = w + "interval must be > 0"; end %#ok<AGROW>
                sw = obj.sweep(st.sweep);
                longest = 0;
                for x = sw.outputs(:)'
                    if ismember(x.pattern, obj.names("patterns")), longest = max(longest, EPPattern.lengthMs(obj.pattern(x.pattern))); end
                end
                if longest / 1000 > st.interval
                    errs(end+1, 1) = w + sprintf("the sweep (%g ms) is longer than the interval (%g s)", longest, st.interval); %#ok<AGROW>
                end
                ch = st.change;
                if ch.pattern == "", continue; end
                if ~ismember(ch.pattern, [string.empty sw.outputs.pattern])
                    errs(end+1, 1) = w + "changes " + ch.pattern + ", which sweep " + st.sweep + " does not play"; continue %#ok<AGROW>
                end
                if ~ismember(ch.field, EPPattern.ChangeFields), errs(end+1, 1) = w + "cannot change " + ch.field; continue; end %#ok<AGROW>
                p0 = obj.pattern(ch.pattern);
                if ch.train < 1 || ch.train > numel(p0.trains), errs(end+1, 1) = w + ch.pattern + " has no train " + ch.train; continue; end %#ok<AGROW>
                last = EPPattern.change(p0, ch.train, ch.field, (st.repeats - 1) * ch.step);
                [e, ~] = EPPattern.validate(last);
                errs = [errs; w + "at the last repeat, " + e]; %#ok<AGROW>
                if EPPattern.lengthMs(last) / 1000 > st.interval
                    errs(end+1, 1) = w + "at the last repeat the sweep is longer than the interval"; %#ok<AGROW>
                end
            end
        end
    end

    methods (Static)
        function f = defaultFile()
            f = fullfile(fileparts(rigSettingsFile()), "protocols.json");
        end

        function s = newSweep(name)
            s = struct("name", string(name), "outputs", struct("output", {}, "pattern", {}));
        end

        function p = newProtocol(name)
            p = struct("name", string(name), "steps", EPLibrary.newStep(""));
            p.steps = p.steps([]);
        end

        function st = newStep(sweep)
            st = struct("sweep", string(sweep), "repeats", 1, "interval", 5, ...
                "change", struct("pattern", "", "train", 1, "field", "amplitude", "step", 0));
        end

        function u = unitsFor(out)
            %UNITSFOR The pattern units an output (rigOutputs entry) takes.
            switch out.kind
                case "amp", u = ["mV", "pA"];
                case "do",  u = "TTL";
                otherwise,  u = out.units;
            end
        end
    end

    methods (Access = private)
        function rename(obj, kind, old, new)
            switch kind
                case "patterns"
                    for k = 1:numel(obj.Sweeps)
                        o = obj.Sweeps(k).outputs;
                        for j = 1:numel(o), if o(j).pattern == old, o(j).pattern = new; end, end
                        obj.Sweeps(k).outputs = o;
                    end
                    for k = 1:numel(obj.Protocols)
                        for j = 1:numel(obj.Protocols(k).steps)
                            if obj.Protocols(k).steps(j).change.pattern == old, obj.Protocols(k).steps(j).change.pattern = new; end
                        end
                    end
                case "sweeps"
                    for k = 1:numel(obj.Protocols)
                        for j = 1:numel(obj.Protocols(k).steps)
                            if obj.Protocols(k).steps(j).sweep == old, obj.Protocols(k).steps(j).sweep = new; end
                        end
                    end
            end
        end

        function fillExample(obj)
            % A starting library: test step, I-V family, paired pulses, a stimulator pulse.
            p = EPPattern.new("IV step", "pA");
            p.trains = EPPattern.train(Delay=100, Width=500, Amplitude=-100);
            p.length = 800;
            obj.Patterns(end+1) = p;
            p = EPPattern.new("VC step -10 mV", "mV");
            p.trains = EPPattern.train(Delay=20, Width=50, Amplitude=-10);
            obj.Patterns(end+1) = p;
            p = EPPattern.new("paired pulse 50 ms", "V");
            p.trains = EPPattern.train(Delay=100, Number=2, Period=50, Width=0.2, Amplitude=5);
            obj.Patterns(end+1) = p;
            p = EPPattern.new("ramp -100 to +50 pA", "pA");
            p.trains = [EPPattern.train(Delay=50, Width=1000, Amplitude=-100), ...
                EPPattern.train(Delay=50, Width=1000, Amplitude=150, Shape="ramp up")];
            obj.Patterns(end+1) = p;
            s = EPLibrary.newSweep("IV family");
            s.outputs = struct("output", "ch1 command", "pattern", "IV step");
            obj.Sweeps(end+1) = s;
            s = EPLibrary.newSweep("VC test");
            s.outputs = struct("output", "ch1 command", "pattern", "VC step -10 mV");
            obj.Sweeps(end+1) = s;
            pr = EPLibrary.newProtocol("IV -100 to +50 pA");
            st = EPLibrary.newStep("IV family"); st.repeats = 7; st.interval = 3;
            st.change = struct("pattern", "IV step", "train", 1, "field", "amplitude", "step", 25);
            pr.steps = st;
            obj.Protocols(end+1) = pr;
            obj.File = "";
            obj.Dirty = true;
        end
    end
end

function tf = unitsFit(units, out)
tf = ismember(units, EPLibrary.unitsFor(out));
end

function p = propOf(kind)
switch kind
    case "patterns",  p = "Patterns";
    case "sweeps",    p = "Sweeps";
    case "protocols", p = "Protocols";
    otherwise, error("EPLibrary:kind", "Unknown kind %s.", kind);
end
end

function v = field(s, f, d)
if nargin < 3, d = []; end
if isstruct(s) && isfield(s, f) && ~isempty(s.(f)), v = s.(f); else, v = d; end
end

function c = cells(x)
% decoded JSON array (struct array, cell array or empty) -> 1 x n cell
if isempty(x), c = {}; elseif iscell(x), c = x(:)'; else, c = num2cell(x(:)'); end
end

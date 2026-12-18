classdef ProtocolsPanel < handle
    %PROTOCOLSPANEL Edit output patterns, sweeps and protocols (EPLibrary), and run protocols.
    %
    %   p = ProtocolsPanel(parent, Library=EPLibrary(), RunFcn=@(name) ..., ...)
    %
    %   Three editors on one library:
    %     Patterns   the list; name, units, baseline, length and the trains
    %                table (delay, number, period, width, amplitude, step,
    %                shape); a preview of the sum with each train dashed
    %     Sweeps     which pattern each named output plays; the outputs stacked
    %     Protocols  steps (sweep, repeats, interval, and one train field that
    %                changes by a step on each repeat); the family the selected
    %                step plays; Run / Pause / Stop and progress
    %   Edits go straight into the library; Save writes it (Load..., Save as...
    %   for other files). Problems are listed at the bottom; a protocol with
    %   errors does not run.

    properties
        Library = []                     % EPLibrary
        RunFcn = []                      % f(protocolName)
        PauseFcn = []                    % f() pause / resume
        StopFcn = []                     % f()
        ChangedFcn = []                  % f() after the library's names or contents change
        OutputsFcn = @() rigOutputs()    % the rig's named outputs
        Rate (1,1) double = 10000        % preview sample rate
    end

    properties (Access = private)
        UI = struct()
    end

    properties (Constant)
        None = '(none)'
    end

    methods
        function obj = ProtocolsPanel(parent, opts)
            arguments
                parent
                opts.Library = []
                opts.RunFcn = []
                opts.PauseFcn = []
                opts.StopFcn = []
                opts.ChangedFcn = []
                opts.OutputsFcn = @() rigOutputs()
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
            if isempty(obj.Library), obj.Library = EPLibrary(); end
            obj.build(parent);
            obj.refreshAll();
        end

        function setLibrary(obj, lib)
            obj.Library = lib;
            obj.refreshAll();
            obj.changed(false);
        end

        function loadFile(obj, file)
            obj.setLibrary(EPLibrary(file));
            obj.status("Loaded " + file);
        end

        function saveFile(obj, file)
            if nargin < 2, file = obj.Library.File; end
            obj.Library.save(file);
            obj.showFile();
            obj.status("Saved " + obj.Library.File);
        end

        function select(obj, kind, name)
            %SELECT Show one pattern / sweep / protocol in its editor.
            lb = obj.UI.(kind).list;
            if ~ismember(name, string(lb.Items)), return; end
            lb.Value = name;
            obj.UI.tabs.SelectedTab = obj.UI.(kind).tab;
            obj.show(kind);
        end

        function name = selected(obj, kind)
            name = string(obj.UI.(kind).list.Value);
            if isempty(name) || ~ismember(name, obj.Library.names(kind)), name = ""; end
        end

        function setRunState(obj, state, text)
            %SETRUNSTATE "idle" / "running" / "paused" / "stopping", and the progress line.
            u = obj.UI.protocols;
            idle = state == "idle";
            u.run.Enable = idle; u.pause.Enable = ~idle && state ~= "stopping"; u.stop.Enable = ~idle;
            if state == "paused", u.pause.Text = "Resume"; else, u.pause.Text = "Pause"; end
            u.progress.Text = text;
        end

        function u = controls(obj)
            %CONTROLS The controls, for scripting and tests.
            u = obj.UI;
        end

        function refreshAll(obj)
            for kind = ["patterns", "sweeps", "protocols"], obj.fillList(kind, ""); end
            obj.showFile();
            obj.check();
        end
    end

    methods (Access = private)
        %% layout
        function build(obj, parent)
            g = uigridlayout(parent, [3 1], RowHeight={30, "1x", 70}, Padding=[8 8 8 8], RowSpacing=6);
            bar = uigridlayout(g, [1 5], ColumnWidth={90, 90, 90, "1x", "1.5x"}, Padding=[0 0 0 0]);
            uibutton(bar, Text="Load...", ButtonPushedFcn=@(~, ~) obj.loadDialog());
            uibutton(bar, Text="Save", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.saveFile());
            uibutton(bar, Text="Save as...", ButtonPushedFcn=@(~, ~) obj.saveDialog());
            obj.UI.file = uilabel(bar, Text="");
            obj.UI.status = uilabel(bar, Text="", FontColor=[0.3 0.3 0.3], HorizontalAlignment="right");
            tg = uitabgroup(g);
            obj.UI.tabs = tg;
            obj.buildPatterns(uitab(tg, Title="Patterns"));
            obj.buildSweeps(uitab(tg, Title="Sweeps"));
            obj.buildProtocols(uitab(tg, Title="Protocols"));
            obj.UI.check = uitextarea(g, Editable="off", Value="", FontSize=12);
        end

        function u = buildList(obj, g, kind)
            % list of names with New / Copy / Delete under it
            lg = uigridlayout(g, [2 1], RowHeight={"1x", 26}, Padding=[0 0 0 0]);
            u.list = uilistbox(lg, Items={}, ValueChangedFcn=@(~, ~) obj.show(kind));
            bg = uigridlayout(lg, [1 3], Padding=[0 0 0 0], ColumnSpacing=4);
            uibutton(bg, Text="New", ButtonPushedFcn=@(~, ~) obj.newItem(kind, false));
            uibutton(bg, Text="Copy", ButtonPushedFcn=@(~, ~) obj.newItem(kind, true));
            uibutton(bg, Text="Delete", ButtonPushedFcn=@(~, ~) obj.deleteItem(kind));
        end

        function buildPatterns(obj, tab)
            g = uigridlayout(tab, [1 3], ColumnWidth={210, 640, "1x"}, Padding=[6 6 6 6]);
            u = obj.buildList(g, "patterns");
            u.tab = tab;
            m = uigridlayout(g, [7 4], RowHeight={24, 24, 34, "1x", 26, 22, 0}, ColumnWidth={90, 200, 90, "1x"}, Padding=[0 0 0 0]);
            uilabel(m, Text="Name");
            u.name = uieditfield(m, Value="", ValueChangedFcn=@(~, ~) obj.patternEdited());
            uilabel(m, Text="Units");
            u.units = uidropdown(m, Items=["mV", "pA", "V", "TTL"], Editable="on", ValueChangedFcn=@(~, ~) obj.patternEdited());
            uilabel(m, Text="Baseline");
            u.baseline = uieditfield(m, "numeric", Value=0, ValueChangedFcn=@(~, ~) obj.patternEdited());
            uilabel(m, Text="Length (ms)");
            u.length = uieditfield(m, "numeric", Value=0, Limits=[0 Inf], ValueChangedFcn=@(~, ~) obj.patternEdited(), ...
                Tooltip="0 = from the trains: last pulse end + 10 ms");
            h = uilabel(m, Text="Trains add up (TTL: OR). Times in ms; amplitude and step in the pattern's units; " + ...
                "step is added at each later pulse. Length 0 = last pulse + 10 ms.", WordWrap="on", FontColor=[0.35 0.35 0.35]);
            h.Layout.Column = [1 4];
            u.trains = uitable(m, ColumnName=["delay (ms)", "number", "period (ms)", "Hz", "width (ms)", "amplitude", "step", "shape"], ...
                ColumnEditable=[true true true false true true true true], RowName={}, SelectionType="row", ...
                ColumnFormat={'numeric', 'numeric', 'numeric', 'numeric', 'numeric', 'numeric', 'numeric', cellstr(EPPattern.Shapes)}, ...
                ColumnWidth={75, 60, 80, 55, 75, 80, 60, 95}, Data=cell(0, 8), CellEditCallback=@(~, ~) obj.patternEdited());
            u.trains.Layout.Row = 4; u.trains.Layout.Column = [1 4];
            bg = uigridlayout(m, [1 3], ColumnWidth={100, 100, "1x"}, Padding=[0 0 0 0]);
            bg.Layout.Row = 5; bg.Layout.Column = [1 4];
            uibutton(bg, Text="Add train", ButtonPushedFcn=@(~, ~) obj.addTrain());
            uibutton(bg, Text="Remove train", ButtonPushedFcn=@(~, ~) obj.removeTrain());
            u.info = uilabel(m, Text="", FontWeight="bold");
            u.info.Layout.Row = 6; u.info.Layout.Column = [1 4];
            u.ax = uiaxes(g);
            xlabel(u.ax, "ms"); u.ax.XGrid = "on"; u.ax.YGrid = "on"; u.ax.Box = "on";
            disableDefaultInteractivity(u.ax);
            obj.UI.patterns = u;
        end

        function buildSweeps(obj, tab)
            g = uigridlayout(tab, [1 3], ColumnWidth={210, 520, "1x"}, Padding=[6 6 6 6]);
            u = obj.buildList(g, "sweeps");
            u.tab = tab;
            m = uigridlayout(g, [4 2], RowHeight={24, "1x", 22, 40}, ColumnWidth={90, "1x"}, Padding=[0 0 0 0]);
            uilabel(m, Text="Name");
            u.name = uieditfield(m, Value="", ValueChangedFcn=@(~, ~) obj.sweepEdited());
            u.outputs = uitable(m, ColumnName=["Output", "Line", "Takes", "Pattern"], ColumnEditable=[false false false true], ...
                RowName={}, ColumnWidth={130, 100, 70, "auto"}, Data=cell(0, 4), CellEditCallback=@(~, ~) obj.sweepEdited());
            u.outputs.Layout.Column = [1 2];
            u.info = uilabel(m, Text="", FontWeight="bold"); u.info.Layout.Column = [1 2];
            h = uilabel(m, WordWrap="on", FontColor=[0.35 0.35 0.35], Text="The patterns start together. " + ...
                "Outputs with no pattern stay at 0 V / low. Outputs come from the Settings tab.");
            h.Layout.Column = [1 2];
            u.preview = uipanel(g, BorderType="none", BackgroundColor="w");
            obj.UI.sweeps = u;
        end

        function buildProtocols(obj, tab)
            g = uigridlayout(tab, [1 3], ColumnWidth={210, 650, "1x"}, Padding=[6 6 6 6]);
            u = obj.buildList(g, "protocols");
            u.tab = tab;
            m = uigridlayout(g, [6 2], RowHeight={24, "1x", 26, 40, 30, 24}, ColumnWidth={90, "1x"}, Padding=[0 0 0 0]);
            uilabel(m, Text="Name");
            u.name = uieditfield(m, Value="", ValueChangedFcn=@(~, ~) obj.protocolEdited());
            u.steps = uitable(m, ColumnName=["Sweep", "Repeats", "Interval (s)", "Change pattern", "Train", "Field", "Step"], ...
                ColumnEditable=true, RowName="numbered", SelectionType="row", ...
                ColumnWidth={140, 60, 85, 140, 45, 80, 55}, Data=cell(0, 7), ...
                CellEditCallback=@(~, ~) obj.protocolEdited(), SelectionChangedFcn=@(~, ~) obj.drawProtocol());
            u.steps.Layout.Column = [1 2];
            bg = uigridlayout(m, [1 5], ColumnWidth={90, 90, 60, 60, "1x"}, Padding=[0 0 0 0]);
            bg.Layout.Column = [1 2];
            uibutton(bg, Text="Add step", ButtonPushedFcn=@(~, ~) obj.addStep());
            uibutton(bg, Text="Remove", ButtonPushedFcn=@(~, ~) obj.removeStep());
            uibutton(bg, Text="Up", ButtonPushedFcn=@(~, ~) obj.moveStep(-1));
            uibutton(bg, Text="Down", ButtonPushedFcn=@(~, ~) obj.moveStep(1));
            u.info = uilabel(m, Text="", WordWrap="on", FontWeight="bold", VerticalAlignment="top");
            u.info.Layout.Column = [1 2];
            rg = uigridlayout(m, [1 4], ColumnWidth={100, 100, 100, "1x"}, Padding=[0 0 0 0]);
            rg.Layout.Column = [1 2];
            u.run = uibutton(rg, Text="Run", FontWeight="bold", BackgroundColor=[0.75 0.9 0.75], ...
                ButtonPushedFcn=@(~, ~) obj.runPushed());
            u.pause = uibutton(rg, Text="Pause", Enable="off", ButtonPushedFcn=@(~, ~) obj.call(obj.PauseFcn));
            u.stop = uibutton(rg, Text="Stop", Enable="off", ButtonPushedFcn=@(~, ~) obj.call(obj.StopFcn));
            h = uilabel(rg, Text="Runs while recording (Record tab).", FontColor=[0.35 0.35 0.35]);
            h.Layout.Column = 4;
            u.progress = uilabel(m, Text="", FontWeight="bold", FontColor=[0 0.4 0.7]);
            u.progress.Layout.Column = [1 2];
            u.ax = uiaxes(g);
            xlabel(u.ax, "ms"); u.ax.XGrid = "on"; u.ax.YGrid = "on"; u.ax.Box = "on";
            disableDefaultInteractivity(u.ax);
            obj.UI.protocols = u;
        end

        %% lists
        function fillList(obj, kind, pick)
            lb = obj.UI.(kind).list;
            n = obj.Library.names(kind);
            if pick == "", pick = string(lb.Value); if isempty(pick), pick = ""; end, end
            lb.Items = cellstr(n);
            if isempty(n), lb.Value = {};
            elseif ismember(pick, n), lb.Value = char(pick);
            else, lb.Value = char(n(1)); end
            obj.show(kind);
        end

        function show(obj, kind)
            switch kind
                case "patterns",  obj.showPattern();
                case "sweeps",    obj.showSweep();
                case "protocols", obj.showProtocol();
            end
        end

        function newItem(obj, kind, copy)
            lib = obj.Library;
            cur = obj.selected(kind);
            if copy && cur ~= ""
                switch kind
                    case "patterns",  x = lib.pattern(cur);
                    case "sweeps",    x = lib.sweep(cur);
                    case "protocols", x = lib.protocol(cur);
                end
                x.name = lib.uniqueName(kind, cur + " copy");
            else
                switch kind
                    case "patterns",  x = EPPattern.new(lib.uniqueName(kind, "new pattern"), "mV");
                    case "sweeps"
                        x = EPLibrary.newSweep(lib.uniqueName(kind, "new sweep"));
                    case "protocols"
                        x = EPLibrary.newProtocol(lib.uniqueName(kind, "new protocol"));
                        s = lib.names("sweeps");
                        if ~isempty(s), x.steps = EPLibrary.newStep(s(1)); end
                end
            end
            lib.put(kind, x);
            obj.fillList(kind, x.name);
            obj.UI.tabs.SelectedTab = obj.UI.(kind).tab;
            obj.changed(true);
        end

        function deleteItem(obj, kind)
            cur = obj.selected(kind);
            if cur == "", return; end
            obj.Library.remove(kind, cur);
            obj.fillList(kind, "");
            obj.changed(true);
            obj.status("Deleted " + cur + ".");
        end

        function ok = rename(obj, kind, x, old)
            % put x in place of old; refuse a clash and put the old name back
            ok = true;
            try
                obj.Library.put(kind, x, old);
            catch e
                ok = false;
                obj.status(e.message, true);
                obj.UI.(kind).name.Value = old;
                return
            end
            if x.name ~= old
                obj.fillList(kind, x.name);
                other = setdiff(["patterns", "sweeps", "protocols"], kind);
                for k = other, obj.fillList(k, ""); end     % references renamed
            end
        end

        %% patterns
        function showPattern(obj)
            u = obj.UI.patterns;
            name = obj.selected("patterns");
            ctl = [u.name u.units u.baseline u.length u.trains];
            if name == ""
                set(ctl, Enable="off"); u.trains.Data = cell(0, 8); u.info.Text = ""; cla(u.ax); return
            end
            set(ctl, Enable="on");
            p = obj.Library.pattern(name);
            u.name.Value = p.name;
            units = unique(["mV", "pA", "V", "TTL", obj.outputUnits(), p.units], "stable");
            u.units.Items = units; u.units.Value = p.units;
            u.baseline.Value = p.baseline; u.length.Value = p.length;
            d = cell(numel(p.trains), 8);
            for k = 1:numel(p.trains)
                t = p.trains(k);
                d(k, :) = {t.delay, t.number, t.period, hz(t), t.width, t.amplitude, t.step, char(t.shape)};
            end
            u.trains.Data = d;
            obj.drawPattern(p);
        end

        function p = readPattern(obj)
            u = obj.UI.patterns;
            p = EPPattern.new(strtrim(string(u.name.Value)), strtrim(string(u.units.Value)));
            p.baseline = u.baseline.Value; p.length = u.length.Value;
            p.trains = p.trains([]);
            d = u.trains.Data;
            for k = 1:size(d, 1)
                v = cellfun(@num, d(k, [1 2 3 5 6 7]));
                p.trains(k) = EPPattern.train(Delay=v(1), Number=v(2), Period=v(3), Width=v(4), ...
                    Amplitude=v(5), Step=v(6), Shape=string(d{k, 8}));
            end
        end

        function patternEdited(obj)
            old = obj.selected("patterns");
            if old == "", return; end
            p = obj.readPattern();
            if p.name == "", obj.status("A pattern needs a name.", true); obj.UI.patterns.name.Value = old; return; end
            if ~obj.rename("patterns", p, old), return; end
            d = obj.UI.patterns.trains.Data;
            for k = 1:size(d, 1), d{k, 4} = hz(p.trains(k)); end
            obj.UI.patterns.trains.Data = d;
            obj.drawPattern(p);
            obj.changed(true);
        end

        function addTrain(obj)
            if obj.selected("patterns") == "", return; end
            d = obj.UI.patterns.trains.Data;
            if isempty(d), t = EPPattern.train();
            else, t = EPPattern.train(Delay=num(d{end, 1}), Period=num(d{end, 3}), Width=num(d{end, 5})); end
            obj.UI.patterns.trains.Data = [d; {t.delay, t.number, t.period, hz(t), t.width, t.amplitude, t.step, char(t.shape)}];
            obj.patternEdited();
        end

        function removeTrain(obj)
            u = obj.UI.patterns.trains;
            if isempty(u.Data), return; end
            r = u.Selection; if isempty(r), r = size(u.Data, 1); end
            u.Data(unique(r(:, 1)), :) = [];
            obj.patternEdited();
        end

        function drawPattern(obj, p)
            ax = obj.UI.patterns.ax;
            cla(ax); hold(ax, "on");
            [y, t] = EPPattern.build(p, obj.Rate);
            if numel(p.trains) > 1
                for k = 1:numel(p.trains)
                    q = p; q.trains = p.trains(k);
                    plot(ax, t * 1e3, EPPattern.build(q, obj.Rate, numel(y)), "--", LineWidth=0.8);
                end
            end
            plot(ax, t * 1e3, y, "k", LineWidth=1.5);
            hold(ax, "off");
            ylabel(ax, p.units); title(ax, p.name, Interpreter="none");
            xlim(ax, [0 max(t(end) * 1e3, 1)]);
            r = [min(y) max(y)]; if diff(r) == 0, r = r + [-1 1]; end
            ylim(ax, r + [-0.1 0.1] * diff(r));
            obj.UI.patterns.info.Text = EPPattern.describe(p, obj.Rate);
        end

        %% sweeps
        function showSweep(obj)
            u = obj.UI.sweeps;
            name = obj.selected("sweeps");
            delete(u.preview.Children);
            if name == "", set([u.name u.outputs], Enable="off"); u.outputs.Data = cell(0, 4); u.info.Text = ""; return; end
            set([u.name u.outputs], Enable="on");
            s = obj.Library.sweep(name);
            u.name.Value = s.name;
            outs = obj.outputs();
            names = [string.empty outs.name];
            extra = setdiff([string.empty s.outputs.output], names, "stable");   % in the sweep, not on this rig
            d = cell(numel(names) + numel(extra), 4);
            for k = 1:numel(names)
                d(k, 1:3) = {char(names(k)), char(outs(k).line), char(strjoin(EPLibrary.unitsFor(outs(k)), "/"))};
            end
            for k = 1:numel(extra), d(numel(names) + k, 1:3) = {char(extra(k)), 'not on this rig', ''}; end
            for k = 1:size(d, 1)
                j = find([string.empty s.outputs.output] == d{k, 1}, 1);
                if isempty(j), d{k, 4} = obj.None; else, d{k, 4} = char(s.outputs(j).pattern); end
            end
            u.outputs.ColumnFormat = {'char', 'char', 'char', [{obj.None}, cellstr(obj.Library.names("patterns"))]};
            u.outputs.Data = d;
            obj.drawSweep(s);
        end

        function sweepEdited(obj)
            old = obj.selected("sweeps");
            if old == "", return; end
            u = obj.UI.sweeps;
            s = EPLibrary.newSweep(strtrim(string(u.name.Value)));
            if s.name == "", obj.status("A sweep needs a name.", true); u.name.Value = old; return; end
            d = u.outputs.Data;
            for k = 1:size(d, 1)
                if string(d{k, 4}) == obj.None || string(d{k, 4}) == "", continue; end
                s.outputs(end+1) = struct("output", string(d{k, 1}), "pattern", string(d{k, 4}));
            end
            if ~obj.rename("sweeps", s, old), return; end
            delete(u.preview.Children);
            obj.drawSweep(s);
            obj.changed(true);
        end

        function drawSweep(obj, s)
            u = obj.UI.sweeps;
            o = s.outputs([s.outputs.pattern] ~= "");
            o = o(ismember([string.empty o.pattern], obj.Library.names("patterns")));
            if isempty(o), u.info.Text = "No patterns"; return; end
            tl = tiledlayout(u.preview, numel(o), 1, TileSpacing="compact", Padding="compact");
            ms = 0;
            for k = 1:numel(o)
                p = obj.Library.pattern(o(k).pattern);
                ms = max(ms, EPPattern.lengthMs(p));
            end
            n = round(ms * obj.Rate / 1000) + 2;
            for k = 1:numel(o)
                p = obj.Library.pattern(o(k).pattern);
                [y, t] = EPPattern.build(p, obj.Rate, n);
                ax = nexttile(tl);
                plot(ax, t * 1e3, y, "k", LineWidth=1.2);
                ylabel(ax, o(k).output + " (" + p.units + ")", Interpreter="none");
                title(ax, p.name, Interpreter="none", FontWeight="normal");
                r = [min(y) max(y)]; if diff(r) == 0, r = r + [-1 1]; end
                ylim(ax, r + [-0.1 0.1] * diff(r)); grid(ax, "on");
                if k < numel(o), ax.XTickLabel = []; else, xlabel(ax, "ms"); end
                disableDefaultInteractivity(ax);
            end
            u.info.Text = sprintf("%g ms, %d output(s)", ms, numel(o));
        end

        %% protocols
        function showProtocol(obj)
            u = obj.UI.protocols;
            name = obj.selected("protocols");
            if name == "", set([u.name u.steps], Enable="off"); u.steps.Data = cell(0, 7); u.info.Text = ""; cla(u.ax); return; end
            set([u.name u.steps], Enable="on");
            p = obj.Library.protocol(name);
            u.name.Value = p.name;
            pats = [{obj.None}, cellstr(obj.Library.names("patterns"))];
            u.steps.ColumnFormat = {cellstr(obj.Library.names("sweeps")), 'numeric', 'numeric', pats, 'numeric', ...
                cellstr(EPPattern.ChangeFields), 'numeric'};
            d = cell(numel(p.steps), 7);
            for k = 1:numel(p.steps)
                st = p.steps(k); ch = st.change;
                cp = char(ch.pattern); if ch.pattern == "", cp = obj.None; end
                d(k, :) = {char(st.sweep), st.repeats, st.interval, cp, ch.train, char(ch.field), ch.step};
            end
            u.steps.Data = d;
            obj.drawProtocol();
        end

        function protocolEdited(obj)
            old = obj.selected("protocols");
            if old == "", return; end
            u = obj.UI.protocols;
            p = EPLibrary.newProtocol(strtrim(string(u.name.Value)));
            if p.name == "", obj.status("A protocol needs a name.", true); u.name.Value = old; return; end
            d = u.steps.Data;
            for k = 1:size(d, 1)
                st = EPLibrary.newStep(string(d{k, 1}));
                st.repeats = num(d{k, 2}); st.interval = num(d{k, 3});
                cp = string(d{k, 4}); if cp == obj.None, cp = ""; end
                st.change = struct("pattern", cp, "train", num(d{k, 5}), "field", string(d{k, 6}), "step", num(d{k, 7}));
                p.steps(end+1) = st;
            end
            if ~obj.rename("protocols", p, old), return; end
            obj.drawProtocol();
            obj.changed(true);
        end

        function addStep(obj)
            if obj.selected("protocols") == "", return; end
            s = obj.Library.names("sweeps");
            if isempty(s), obj.status("Make a sweep first.", true); return; end
            d = obj.UI.protocols.steps.Data;
            if isempty(d), row = {char(s(1)), 1, 5, obj.None, 1, 'amplitude', 0}; else, row = d(end, :); end
            obj.UI.protocols.steps.Data = [d; row];
            obj.protocolEdited();
        end

        function removeStep(obj)
            u = obj.UI.protocols.steps;
            if isempty(u.Data), return; end
            r = u.Selection; if isempty(r), r = size(u.Data, 1); end
            u.Data(unique(r(:, 1)), :) = [];
            obj.protocolEdited();
        end

        function moveStep(obj, dir)
            u = obj.UI.protocols.steps;
            r = u.Selection;
            if isempty(r), return; end
            r = r(1); j = r + dir;
            if j < 1 || j > size(u.Data, 1), return; end
            u.Data([r j], :) = u.Data([j r], :);
            obj.protocolEdited();
            u.Selection = j;
        end

        function drawProtocol(obj)
            u = obj.UI.protocols;
            cla(u.ax);
            name = obj.selected("protocols");
            if name == "", return; end
            lib = obj.Library;
            try
                plan = lib.plan(name);
            catch e
                u.info.Text = e.message; return
            end
            p = lib.protocol(name);
            lines = strings(0);
            for k = 1:numel(p.steps)
                e = plan([plan.step] == k);
                s = sprintf("Step %d: %s x%d every %g s", k, p.steps(k).sweep, p.steps(k).repeats, p.steps(k).interval);
                if ~isempty(e) && ~isnan(e(1).value)
                    s = s + sprintf(", %s %s train %d from %g to %g", e(1).change.pattern, e(1).change.field, ...
                        e(1).change.train, e(1).value, e(end).value);
                end
                lines(end+1) = s; %#ok<AGROW>
            end
            if isempty(plan), tot = 0; else, tot = plan(end).start + plan(end).interval; end
            u.info.Text = sprintf("%d sweeps, about %.0f s.  ", numel(plan), tot) + strjoin(lines, ";  ");
            % the family the selected step plays
            r = u.steps.Selection; if isempty(r), k = 1; else, k = r(1); end
            if k > numel(p.steps) || ~ismember(p.steps(k).sweep, lib.names("sweeps")), return; end
            e = plan([plan.step] == k);
            sw = lib.sweep(p.steps(k).sweep);
            pn = p.steps(k).change.pattern;
            if pn == "" || ~ismember(pn, lib.names("patterns"))
                o = sw.outputs([sw.outputs.pattern] ~= "");
                if isempty(o) || ~ismember(o(1).pattern, lib.names("patterns")), return; end
                pn = o(1).pattern;
            end
            hold(u.ax, "on");
            c = parula(max(numel(e), 2) + 1);
            for j = 1:numel(e)
                q = lib.pattern(pn);
                if ~isempty(e(j).patch), q = e(j).patch; end
                [y, t] = EPPattern.build(q, obj.Rate);
                plot(u.ax, t * 1e3, y, Color=c(j, :), LineWidth=1);
            end
            hold(u.ax, "off");
            yl = ylim(u.ax); ylim(u.ax, yl + [-0.05 0.05] * diff(yl));
            ylabel(u.ax, lib.pattern(pn).units);
            title(u.ax, sprintf("Step %d: %s", k, pn), Interpreter="none");
        end

        function runPushed(obj)
            name = obj.selected("protocols");
            if name == "", obj.status("Choose a protocol.", true); return; end
            obj.call(obj.RunFcn, name);
        end

        %% file
        function loadDialog(obj)
            [f, p] = uigetfile("*.json", "Load protocols", fileparts(EPLibrary.defaultFile()));
            obj.focus();
            if isequal(f, 0), return; end
            try
                obj.loadFile(fullfile(p, f));
            catch e
                obj.status("Could not load: " + e.message, true);
            end
        end

        function saveDialog(obj)
            f0 = obj.Library.File; if f0 == "", f0 = EPLibrary.defaultFile(); end
            [f, p] = uiputfile("*.json", "Save protocols as", f0);
            obj.focus();
            if isequal(f, 0), return; end
            obj.saveFile(fullfile(p, f));
        end

        function showFile(obj)
            f = obj.Library.File; if f == "", f = "(not saved)"; end
            if obj.Library.Dirty, f = f + "  *"; end
            obj.UI.file.Text = "Library: " + f;
        end

        %% helpers
        function changed(obj, edited)
            if edited, obj.Library.Dirty = true; end
            obj.showFile();
            obj.check();
            if ~isempty(obj.ChangedFcn)
                try, obj.ChangedFcn(); catch, end
            end
        end

        function check(obj)
            [errs, warns] = obj.Library.check(obj.outputs());
            msg = [("Error: " + errs); ("Warning: " + warns)];
            if isempty(msg), msg = "No problems found."; end
            obj.UI.check.Value = cellstr(msg);
            if isempty(errs), obj.UI.check.FontColor = [0 0.45 0]; else, obj.UI.check.FontColor = [0.8 0.1 0.1]; end
        end

        function o = outputs(obj)
            try, o = obj.OutputsFcn(); catch, o = rigOutputs(rigConfig("defaults")); end
        end

        function u = outputUnits(obj)
            o = obj.outputs();
            u = [string.empty o([o.kind] == "ao").units];
        end

        function call(obj, f, varargin)
            if isempty(f), return; end
            try
                f(varargin{:});
            catch e
                obj.status(e.message, true);
            end
        end

        function status(obj, msg, isError)
            if nargin < 3, isError = false; end
            obj.UI.status.Text = msg;
            obj.UI.status.Tooltip = msg;
            if isError, obj.UI.status.FontColor = [0.8 0.1 0.1]; else, obj.UI.status.FontColor = [0.3 0.3 0.3]; end
        end

        function focus(obj)
            f = ancestor(obj.UI.tabs, "figure");
            if ~isempty(f), figure(f); end
        end
    end
end

function v = num(x)
if ischar(x) || isstring(x), v = str2double(x); else, v = double(x); end
if isempty(v), v = NaN; end
end

function f = hz(t)
if t.number > 1 && t.period > 0, f = round(1000 / t.period, 3); else, f = []; end
end

classdef MultiClampPanel < handle
    %MULTICLAMPPANEL Control window for the MultiClamp 700B: the main way to run the amplifier.
    %
    %   amps = openRigAmplifiers();          % every channel Commander exposes
    %   p = MultiClampPanel(amps);           % one column per channel
    %   acq = EPAcquisition(SaveDir=..., AIChannels=0:3, Amplifier=amps);
    %
    %   Share the same amplifier objects with EPAcquisition: every change made
    %   here is then logged in the recording at the scan it was made, and a
    %   change to signal, gain or filters starts a new file at that scan.
    %
    %   Changes made in MultiClamp Commander still show up here: Commander
    %   telegraphs mode, signal, gain, filter and whole-cell changes for every
    %   channel, and the selected channel is re-read every SlowRefreshSeconds.
    %   Values the amplifier does not accept snap to the nearest one it does;
    %   the panel always shows what the amplifier reports.

    properties
        RefreshSeconds (1,1) double = 0.5       % meters, and channels Commander reports changed
        SlowRefreshSeconds (1,1) double = 2     % full re-read of the already-selected channel
    end

    properties (SetAccess = private)
        Figure = []
        Amplifiers = MultiClamp700B.empty
    end

    properties (Access = private)
        Timer = []
        Ch = {}            % per channel: struct of controls and bindings
        Status = []
    end

    properties (Constant, Access = private)
        % setting, label, display units, SI -> display factor ("hold" = mode dependent)
        Numbers = {
            "Holding",             "Holding",          "hold", "hold"
            "TestSignalAmplitude", "Seal test",        "hold", "hold"
            "TestSignalFrequency", "Seal test freq",   "Hz",   1
            "PipetteOffset",       "Pipette offset",   "mV",   1e3
            "FastCompCap",         "Cp fast",          "pF",   1e12
            "FastCompTau",         "Cp fast tau",      "µs",   1e6
            "SlowCompCap",         "Cp slow",          "pF",   1e12
            "SlowCompTau",         "Cp slow tau",      "µs",   1e6
            "WholeCellCompCap",    "Whole cell",       "pF",   1e12
            "WholeCellCompResist", "Whole cell Rs",    "MΩ",   1e-6
            "RsCompBandwidth",     "Rs comp (bw)",     "kHz",  1e-3
            "RsCompCorrection",    "  corr. / pred.",   "%",    1
            "RsCompPrediction",    "Rs prediction",    "%",    1
            "BridgeBalResist",     "Bridge balance",   "MΩ",   1e-6
            "NeutralizationCap",   "Cap. neutralization", "pF", 1e12
            }
    end

    methods
        function obj = MultiClampPanel(amps, opts)
            arguments
                amps = []
                opts.Visible (1,1) logical = true
                opts.RefreshSeconds (1,1) double = 0.5
            end
            if isempty(amps), amps = openRigAmplifiers(); end
            if isempty(amps), error("MultiClampPanel:none", "No MultiClamp channel available. Is MultiClamp Commander running?"); end
            obj.Amplifiers = amps;
            obj.RefreshSeconds = opts.RefreshSeconds;
            obj.build(opts.Visible);
            obj.refresh(true);
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=obj.RefreshSeconds, ...
                BusyMode="drop", TimerFcn=@(~, ~) obj.refresh(), Name="MultiClampPanel");
            start(obj.Timer);
        end

        function refresh(obj, force)
            %REFRESH Update meters, and re-read channels that may have changed.
            %   Meters need no channel selection. A channel's settings are re-read
            %   when Commander telegraphs a change for it, and every
            %   SlowRefreshSeconds if it is already the selected channel (settings
            %   Commander does not telegraph, e.g. holding). Selecting another
            %   channel switches Commander's tab, so the panel avoids it.
            %   refresh(true) re-reads every channel.
            arguments
                obj
                force (1,1) logical = false
            end
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            for k = 1:numel(obj.Amplifiers)
                try
                    a = obj.Amplifiers(k);
                    obj.updateMeters(k);
                    c = obj.Ch{k};
                    if force || a.telegraphCount() ~= c.tgCount || ...
                            (a.isSelected() && toc(c.readTic) >= obj.SlowRefreshSeconds)
                        obj.refreshChannel(k);
                    end
                catch e
                    obj.say("Channel %d: %s", obj.Amplifiers(k).Channel, e.message);
                end
            end
        end

        function close(obj)
            delete(obj);
        end

        function c = controls(obj, k)
            %CONTROLS Controls of channel column k (for tests and scripting).
            c = obj.Ch{k};
        end

        function delete(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer)
                stop(obj.Timer); delete(obj.Timer);
            end
            if ~isempty(obj.Figure) && isvalid(obj.Figure)
                obj.Figure.CloseRequestFcn = '';
                delete(obj.Figure);
            end
        end
    end

    methods (Access = private)
        %% layout
        function build(obj, visible)
            n = numel(obj.Amplifiers);
            obj.Figure = uifigure(Name="MultiClamp 700B", Visible=visible, ...
                Position=[80 80 360*n 600], CloseRequestFcn=@(~, ~) delete(obj));
            g = uigridlayout(obj.Figure, [2 n], RowHeight={'1x', 22}, ColumnSpacing=6, Padding=[6 6 6 6]);
            for k = 1:n
                obj.Ch{k} = obj.buildChannel(g, k);
            end
            obj.Status = uilabel(g, Text="", FontColor=[0.6 0 0]);
            obj.Status.Layout.Row = 2; obj.Status.Layout.Column = unique([1 n]);
        end

        function c = buildChannel(obj, parent, k)
            a = obj.Amplifiers(k);
            p = uipanel(parent, Title=sprintf("Channel %d   (%s)", a.Channel, a.SerialNumber), FontWeight="bold");
            p.Layout.Row = 1; p.Layout.Column = k;
            rows = repmat({22}, 1, 12);
            rows{1} = 34;                       % meters
            rows{7} = '1x';                     % compensation (VC or IC)
            g = uigridlayout(p, [12 1], RowHeight=rows, RowSpacing=4, Padding=[6 6 6 6]);
            c = struct(); c.num = struct(); c.bool = struct(); c.dd = struct(); c.unitLbl = struct();
            c.shown = struct(); c.mode = ""; c.tgCount = -1; c.readTic = tic;

            % meters
            m = uigridlayout(g, [1 3], ColumnWidth={'1x', '1x', 70}, Padding=0);
            c.vm = uilabel(m, Text="Vm", FontSize=16, FontWeight="bold");
            c.im = uilabel(m, Text="Im", FontSize=16, FontWeight="bold");
            c.rf = uilabel(m, Text="Rf", HorizontalAlignment="right");

            % mode
            mg = uigridlayout(g, [1 4], ColumnWidth={60, '1x', '1x', '1x'}, Padding=0);
            uilabel(mg, Text="Mode");
            for md = ["VC", "I=0", "IC"]             % Commander order
                b = uibutton(mg, "state", Text=md, ValueChangedFcn=@(~, ~) obj.act(k, @() a.setMode(md)));
                c.modeBtn.(matlab.lang.makeValidName(md)) = b;
            end

            c = obj.numRow(g, k, c, "Holding", "HoldingEnable");
            c = obj.numRow(g, k, c, ["TestSignalAmplitude", "TestSignalFrequency"], "TestSignalEnable");
            c = obj.numRow(g, k, c, "PipetteOffset", "", "AutoPipetteOffset");

            % mode-specific compensation, VC and IC panels stacked in one cell
            row = 6;
            c.vcPanel = uipanel(g, Title="Voltage-clamp compensation", BorderType="line");
            c.vcPanel.Layout.Row = [row row+1];
            vg = uigridlayout(c.vcPanel, [7 1], RowHeight=repmat({22}, 1, 7), RowSpacing=4, Padding=[4 4 4 4]);
            c = obj.numRow(vg, k, c, ["FastCompCap", "FastCompTau"], "", "AutoFastComp");
            c = obj.numRow(vg, k, c, ["SlowCompCap", "SlowCompTau"], "", "AutoSlowComp");
            c = obj.numRow(vg, k, c, ["WholeCellCompCap", "WholeCellCompResist"], "WholeCellCompEnable", "AutoWholeCellComp");
            c = obj.numRow(vg, k, c, "RsCompBandwidth", "RsCompEnable");
            c = obj.numRow(vg, k, c, ["RsCompCorrection", "RsCompPrediction"], "");
            c.icPanel = uipanel(g, Title="Current-clamp compensation", BorderType="line", Visible="off");
            c.icPanel.Layout.Row = [row row+1];
            ig = uigridlayout(c.icPanel, [3 1], RowHeight=repmat({22}, 1, 3), RowSpacing=4, Padding=[4 4 4 4]);
            c = obj.numRow(ig, k, c, "BridgeBalResist", "BridgeBalEnable", "AutoBridgeBal");
            c = obj.numRow(ig, k, c, "NeutralizationCap", "NeutralizationEnable");

            % outputs
            row = 8;
            c = obj.outputRows(g, k, c, "Primary", row);
            c = obj.outputRows(g, k, c, "Secondary", row + 2);

            % actions
            ag = uigridlayout(g, [1 3], Padding=0);
            ag.Layout.Row = 12;
            uibutton(ag, Text="Pulse", ButtonPushedFcn=@(~, ~) obj.act(k, @() a.run("Pulse")), ...
                Tooltip="Pulse (amplitude and duration as set in Commander)");
            uibutton(ag, Text="Zap", FontColor=[0.7 0 0], ButtonPushedFcn=@(~, ~) obj.act(k, @() a.run("Zap")), ...
                Tooltip="Zap (duration as set in Commander)");
            uibutton(ag, Text="Re-read", ButtonPushedFcn=@(~, ~) obj.refreshChannel(k, true));
        end

        function c = numRow(obj, g, k, c, names, enableName, action)
            % One row: [x enable] label, numeric field(s) with units, [Auto].
            if nargin < 7, action = ""; end
            a = obj.Amplifiers(k);
            nNum = numel(names);
            cols = [{110}, repmat({'1x', 26}, 1, nNum), {48}];
            r = uigridlayout(g, [1 numel(cols)], ColumnWidth=cols, Padding=0, ColumnSpacing=3);
            spec = obj.spec(names(1));
            if enableName ~= ""
                cb = uicheckbox(r, Text=spec{2}, ValueChangedFcn=@(s, ~) obj.act(k, @() a.set(enableName, s.Value)));
                c.bool.(enableName) = cb;
            else
                uilabel(r, Text=spec{2});
            end
            for n = names
                s = obj.spec(n);
                f = uieditfield(r, "numeric", ValueDisplayFormat="%.4g", ...
                    ValueChangedFcn=@(src, ~) obj.act(k, @() a.set(n, src.Value / obj.factor(n, obj.Ch{k}.mode))));
                f.Tooltip = s{2};
                c.num.(n) = f;
                c.unitLbl.(n) = uilabel(r, Text=s{3});
            end
            if action ~= ""
                uibutton(r, Text="Auto", ButtonPushedFcn=@(~, ~) obj.act(k, @() a.run(action)));
            end
        end

        function c = outputRows(obj, g, k, c, which, row)
            a = obj.Amplifiers(k);
            r1 = uigridlayout(g, [1 4], ColumnWidth={110, '1x', 40, 70}, Padding=0, ColumnSpacing=3);
            r1.Layout.Row = row;
            uilabel(r1, Text=which + " output", FontWeight="bold");
            c.dd.(which + "Signal") = uidropdown(r1, Items="-", ...
                ValueChangedFcn=@(s, ~) obj.act(k, @() a.set(which + "Signal", s.Value)));
            uilabel(r1, Text="gain", HorizontalAlignment="right");
            gains = a.(which + "Gains");
            c.dd.(which + "SignalGain") = uidropdown(r1, Items=string(gains), ItemsData=gains, ...
                ValueChangedFcn=@(s, ~) obj.act(k, @() a.set(which + "SignalGain", s.Value)));
            r2 = uigridlayout(g, [1 4], ColumnWidth={110, '1x', 40, 70}, Padding=0, ColumnSpacing=3);
            r2.Layout.Row = row + 1;
            uilabel(r2, Text="   low-pass");
            lp = a.(which + "LPFs");
            c.dd.(which + "SignalLPF") = uidropdown(r2, Items=hzText(lp), ItemsData=lp, ...
                ValueChangedFcn=@(s, ~) obj.act(k, @() a.set(which + "SignalLPF", s.Value)));
            if which == "Primary"
                uilabel(r2, Text="AC", HorizontalAlignment="right");
                hp = MultiClamp700B.PrimaryHPFs;
                c.dd.PrimarySignalHPF = uidropdown(r2, Items=["DC", hzText(hp(2:end))], ItemsData=hp, ...
                    ValueChangedFcn=@(s, ~) obj.act(k, @() a.set("PrimarySignalHPF", s.Value)));
            end
        end

        %% updating
        function refreshChannel(obj, k, force)
            if nargin < 3, force = false; end
            a = obj.Amplifiers(k);
            c = obj.Ch{k};
            st = a.getAll();
            mode = st.mode;
            modeChanged = force || mode ~= c.mode;
            c.mode = mode;
            if modeChanged
                for md = ["VC", "I=0", "IC"]             % Commander order
                    c.modeBtn.(matlab.lang.makeValidName(md)).Value = md == mode;
                end
                c.vcPanel.Visible = mode == "VC";
                c.icPanel.Visible = mode == "IC";
                hu = ifelse(mode == "VC", "mV", "pA");
                c.unitLbl.Holding.Text = hu; c.unitLbl.TestSignalAmplitude.Text = hu;
                for w = ["Primary", "Secondary"]
                    if mode == "VC", d = a.(w + "VC"); else, d = a.(w + "IC"); end
                    c.dd.(w + "Signal").Items = keys(d);
                    c.dd.(w + "Signal").ItemsData = double(values(d));
                end
                c.shown = struct();             % redraw every value in the new mode's units
            end
            for n = string(fieldnames(c.num))'
                if ~isfield(st, n), c.num.(n).Enable = "off"; continue; end
                c.num.(n).Enable = "on";
                if ~isfield(c.shown, n) || ~isequal(c.shown.(n), st.(n))
                    c.num.(n).Value = st.(n) * obj.factor(n, mode);
                end
            end
            for n = string(fieldnames(c.bool))'
                if ~isfield(st, n), c.bool.(n).Enable = "off"; continue; end
                c.bool.(n).Enable = "on";
                c.bool.(n).Value = st.(n);
            end
            for n = string(fieldnames(c.dd))'
                if ~isfield(st, n), continue; end
                setDropdown(c.dd.(n), double(st.(n)));
            end
            c.shown = st;
            try, c.rf.Text = sprintf("Rf %s", ohmText(a.getFeedbackResistor())); catch, end
            c.tgCount = a.telegraphCount();
            c.readTic = tic;
            obj.Ch{k} = c;
            obj.updateMeters(k);
        end

        function updateMeters(obj, k)
            % Meters are shared by both channels in the SDK: no channel selection needed.
            a = obj.Amplifiers(k); c = obj.Ch{k};
            try
                c.vm.Text = sprintf("%.1f mV", a.getMeter(1) * 1e3);
                c.im.Text = sprintf("%.1f pA", a.getMeter(2) * 1e12);
            catch
            end
        end

        function act(obj, k, f)
            % Run a change, report failure in the status line, then show what the amplifier took.
            try
                f();
                obj.say("");
            catch e
                obj.say("Channel %d: %s", obj.Amplifiers(k).Channel, e.message);
            end
            try, obj.refreshChannel(k, true); catch, end
        end

        function f = factor(obj, name, mode)
            s = obj.spec(name);
            f = s{4};
            if isequal(f, "hold"), f = ifelse(mode == "VC", 1e3, 1e12); end
        end

        function s = spec(obj, name)
            i = find([obj.Numbers{:, 1}] == name, 1);
            s = obj.Numbers(i, :);
        end

        function say(obj, varargin)
            if isempty(obj.Status) || ~isvalid(obj.Status), return; end
            obj.Status.Text = sprintf(varargin{:});
        end
    end
end

function setDropdown(dd, v)
    % Select v, adding it to the list if the amplifier reports a value not offered.
    data = dd.ItemsData;
    if isempty(data), return; end
    if ~any(data == v)
        dd.Items = [string(dd.Items), string(v)]; dd.ItemsData = [data, v];
    end
    dd.Value = v;
end

function t = hzText(f)
    t = strings(1, numel(f));
    for i = 1:numel(f)
        if f(i) >= 100000, t(i) = "bypass";
        elseif f(i) >= 1000, t(i) = sprintf("%g kHz", f(i) / 1000);
        else, t(i) = sprintf("%g Hz", f(i));
        end
    end
end

function t = ohmText(r)
    if r >= 1e9, t = sprintf("%g GΩ", r / 1e9); else, t = sprintf("%g MΩ", r / 1e6); end
end

function v = ifelse(c, a, b)
    if c, v = a; else, v = b; end
end

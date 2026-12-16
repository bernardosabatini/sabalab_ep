classdef RigSettingsPanel < handle
    %RIGSETTINGSPANEL Edit the rig settings (board, AI / AO wiring), load and save them as JSON.
    %
    %   p = RigSettingsPanel(parent, ApplyFcn=@(c) ...);   % parent: a uitab, uipanel or uifigure
    %
    %   Shows the settings as rigConfig() returns them: the NI board (chosen by
    %   serial from the connected boards), the MultiClamp serial, the data
    %   folder, and for each amplifier channel the AIs that record its primary
    %   and secondary outputs (with each AI's terminal mode), the AO that drives
    %   its command and its command sensitivities.
    %     Load...   read a settings JSON into the form
    %     Save as...  write the form to a JSON (saveRigConfig)
    %     Defaults  the built-in defaults (rigConfig("defaults"))
    %     Apply     check the form, make it the active settings
    %               (rigSettingsFile(), read by rigConfig) and call ApplyFcn(c)
    %   loadFile / saveFile / apply do the same without dialogs.

    properties
        ApplyFcn = []                       % f(c) after the settings are made active
        CanApplyFcn = []                    % f() -> "" if settings may change now, else the reason
    end

    properties (SetAccess = private)
        Devices = table()                   % listNIDevices()
        Source (1,1) string = ""            % file the form was loaded from
        Dirty (1,1) logical = false         % edited since loaded / applied
    end

    properties (Access = private)
        UI = struct()
        Rows = struct([])                   % per amplifier channel: controls
        Extra = struct()                    % aiTerminal entries for AIs not in the table
    end

    properties (Constant)
        Terminals = ["Differential", "SingleEnded", "SingleEndedNonReferenced"]
        Channels = [1 2]                    % MultiClamp 700B channels
    end

    methods
        function obj = RigSettingsPanel(parent, opts)
            arguments
                parent
                opts.ApplyFcn = []
                opts.CanApplyFcn = []
                opts.Config = []
            end
            obj.ApplyFcn = opts.ApplyFcn;
            obj.CanApplyFcn = opts.CanApplyFcn;
            obj.refreshDevices(false);
            obj.build(parent);
            c = opts.Config;
            if isempty(c), c = rigConfig(); end
            obj.setConfig(c);
        end

        function setConfig(obj, c)
            %SETCONFIG Fill the form from a settings struct (as rigConfig returns).
            obj.fillBoards(c.niSerial);
            obj.UI.ampSerial.Value = c.ampSerial;
            obj.UI.dataDir.Value = c.dataDir;
            used = [];
            for r = 1:numel(obj.Rows)
                row = obj.Rows(r);
                j = find([c.amp.channel] == row.channel, 1);
                row.use.Value = ~isempty(j);
                if isempty(j), a = rigConfig("defaults").amp(r); else, a = c.amp(j); end
                setAI(row.pri, a.aiPrimary); setAI(row.sec, a.aiSecondary);
                row.priTerm.Value = terminalOf(c, a.aiPrimary);
                row.secTerm.Value = terminalOf(c, a.aiSecondary);
                if any(row.ao.ItemsData == a.aoCommand), row.ao.Value = a.aoCommand; else, row.ao.Value = ""; end
                row.vc.Value = a.vcCmdSensitivity * 1e3;
                row.ic.Value = a.icCmdSensitivity * 1e12;
                used = [used a.aiPrimary a.aiSecondary]; %#ok<AGROW>
            end
            % keep terminal modes of AIs the table does not show
            obj.Extra = struct();
            for f = string(fieldnames(c.aiTerminal))'
                if ~ismember(str2double(extractAfter(f, "ai")), used), obj.Extra.(f) = c.aiTerminal.(f); end
            end
            obj.Source = string(c.source);
            obj.UI.source.Text = "Settings: " + obj.Source;
            obj.enableRows();
            obj.setDirty(false);
            obj.check();
        end

        function c = getConfig(obj)
            %GETCONFIG The settings as the form shows them.
            c = rigConfig("defaults");
            c.niSerial = string(obj.UI.board.Value);
            c.ampSerial = strtrim(string(obj.UI.ampSerial.Value));
            c.dataDir = strtrim(string(obj.UI.dataDir.Value));
            c.amp = c.amp([]);
            c.aiTerminal = obj.Extra;
            for row = obj.Rows
                if ~row.use.Value, continue; end
                pri = aiOf(row.pri); sec = aiOf(row.sec);
                c.amp(end+1) = struct("channel", row.channel, "aiPrimary", pri, "aiSecondary", sec, ...
                    "aoCommand", string(row.ao.Value), "vcCmdSensitivity", row.vc.Value / 1e3, ...
                    "icCmdSensitivity", row.ic.Value / 1e12);
                if ~isnan(pri) && row.priTerm.Value ~= "Differential", c.aiTerminal.("ai" + pri) = string(row.priTerm.Value); end
                if ~isnan(sec) && row.secTerm.Value ~= "Differential", c.aiTerminal.("ai" + sec) = string(row.secTerm.Value); end
            end
            c.source = obj.Source;
        end

        function [errs, warns] = check(obj)
            %CHECK Problems with the form: errors block Apply, warnings do not.
            [errs, warns] = RigSettingsPanel.validate(obj.getConfig(), obj.Devices);
            msg = [errs; warns];
            if isempty(msg)
                obj.UI.check.Text = "OK"; obj.UI.check.FontColor = [0 0.5 0];
            else
                obj.UI.check.Text = strjoin([("Error: " + errs); ("Warning: " + warns)], newline);
                if isempty(errs), obj.UI.check.FontColor = [0.75 0.45 0]; else, obj.UI.check.FontColor = [0.8 0.1 0.1]; end
            end
            obj.UI.apply.Enable = isempty(errs);
        end

        function loadFile(obj, file)
            c = rigConfig(file);
            obj.setConfig(c);
            obj.setDirty(true);              % loaded but not yet active
            obj.status("Loaded " + file + ". Apply to use it.");
        end

        function saveFile(obj, file)
            c = obj.getConfig();
            saveRigConfig(c, file);
            obj.Source = string(file);
            obj.UI.source.Text = "Settings: " + obj.Source;
            obj.status("Saved " + file);
        end

        function ok = apply(obj)
            errs = obj.check();
            ok = isempty(errs);
            if ~ok, obj.status("Not applied: fix the errors first.", true); return; end
            if ~isempty(obj.CanApplyFcn)
                why = string(obj.CanApplyFcn());
                if why ~= "", obj.status("Not applied: " + why, true); ok = false; return; end
            end
            c = obj.getConfig();
            saveRigConfig(c, rigSettingsFile());
            c = rigConfig();                 % as everything else will now read it
            if ~isempty(obj.ApplyFcn)
                try
                    obj.ApplyFcn(c);
                catch e
                    obj.status("Applied, but: " + e.message, true); ok = false; return
                end
            end
            obj.Source = c.source;
            obj.UI.source.Text = "Settings: " + obj.Source + " (active)";
            obj.setDirty(false);
            obj.status("Applied: these settings are now active.");
        end

        function u = controls(obj)
            %CONTROLS The form's controls, for scripting and tests.
            u = obj.UI; u.rows = obj.Rows;
        end

        function refreshDevices(obj, refill)
            try
                obj.Devices = listNIDevices();
            catch
                obj.Devices = table(strings(0, 1), strings(0, 1), strings(0, 1), cell(0, 1), cell(0, 1), cell(0, 1), ...
                    VariableNames=["Name", "Model", "Serial", "AI", "AO", "Lines"]);
            end
            if nargin > 1 && refill, obj.fillBoards(string(obj.UI.board.Value)); obj.check(); end
        end
    end

    methods (Static)
        function [errs, warns] = validate(c, devs)
            %VALIDATE Errors (inputs or outputs used twice, a differential input
            %   whose negative line is used elsewhere) and warnings (board not
            %   connected, line not on the board).
            errs = strings(0, 1); warns = strings(0, 1);
            k = find(devs.Serial == c.niSerial, 1);
            if isempty(k)
                warns(end+1) = "board " + c.niSerial + " is not connected";
                aiNames = "ai" + (0:31); aoNames = "ao" + (0:3);
            else
                aiNames = devs.AI{k}; aoNames = devs.AO{k};
            end
            ai = []; who = strings(0);
            for a = c.amp
                for p = ["Primary", "Secondary"]
                    v = a.("ai" + p);
                    if ~isnan(v), ai(end+1) = v; who(end+1) = sprintf("ch%d %s", a.channel, lower(p)); end %#ok<AGROW>
                end
            end
            [u, ~, j] = unique(ai);
            for d = find(accumarray(j(:), 1)' > 1)
                errs(end+1) = sprintf("AI%d is used by %s", u(d), strjoin(who(ai == u(d)), " and ")); %#ok<AGROW>
            end
            for n = unique(ai)
                if ~ismember("ai" + n, aiNames), warns(end+1) = sprintf("AI%d is not on this board", n); end %#ok<AGROW>
                tc = "Differential";
                if isfield(c.aiTerminal, "ai" + n), tc = c.aiTerminal.("ai" + n); end
                if tc ~= "Differential", continue; end
                if mod(n, 16) >= 8
                    errs(end+1) = sprintf("AI%d is the negative input of AI%d: read it single-ended", n, n - 8); %#ok<AGROW>
                elseif ismember(n + 8, ai)
                    errs(end+1) = sprintf("AI%d (differential) uses AI%d as its negative input, but AI%d is in use", n, n + 8, n + 8); %#ok<AGROW>
                end
            end
            ao = [c.amp.aoCommand]; ao = ao(ao ~= "");
            [u, ~, j] = unique(ao);
            for d = find(accumarray(j(:), 1)' > 1)
                errs(end+1) = upper(u(d)) + " drives more than one channel"; %#ok<AGROW>
            end
            for o = unique(ao)
                if ~ismember(o, aoNames), warns(end+1) = upper(o) + " is not on this board"; end %#ok<AGROW>
            end
            if c.ampSerial == "", warns(end+1) = "no MultiClamp serial: the first 700B found is used"; end
        end
    end

    methods (Access = private)
        function build(obj, parent)
            g = uigridlayout(parent, [2 1], RowHeight={"fit", "1x"}, Padding=[12 12 12 12], RowSpacing=10);
            top = uigridlayout(g, [9 4], ColumnWidth={150, 420, 110, "1x"}, ...
                RowHeight={24, 30, 24, 24, 24, 24, 24, 24, 44}, Padding=[0 0 0 0], RowSpacing=8);
            obj.UI.source = uilabel(top, Text="", FontWeight="bold"); obj.UI.source.Layout.Column = [1 4];
            bar = uigridlayout(top, [1 5], ColumnWidth={100, 100, 100, 100, "1x"}, Padding=[0 0 0 0]);
            bar.Layout.Column = [1 4];
            uibutton(bar, Text="Load...", ButtonPushedFcn=@(~, ~) obj.loadDialog());
            uibutton(bar, Text="Save as...", ButtonPushedFcn=@(~, ~) obj.saveDialog());
            uibutton(bar, Text="Defaults", ButtonPushedFcn=@(~, ~) obj.defaultsPushed());
            obj.UI.apply = uibutton(bar, Text="Apply", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.apply());
            obj.UI.status = uilabel(bar, Text="", FontColor=[0.3 0.3 0.3]);

            uilabel(top, Text="DAQ board", FontWeight="bold");
            obj.UI.board = uidropdown(top, Items="", ValueChangedFcn=@(~, ~) obj.boardChanged());
            uibutton(top, Text="Refresh", ButtonPushedFcn=@(~, ~) obj.refreshDevices(true));
            obj.UI.boardInfo = uilabel(top, Text="", FontColor=[0.3 0.3 0.3]);
            uilabel(top, Text="MultiClamp serial", FontWeight="bold");
            obj.UI.ampSerial = uieditfield(top, Value="", ValueChangedFcn=@(~, ~) obj.edited());
            sp = uilabel(top, Text=""); sp.Layout.Column = [3 4];
            uilabel(top, Text="Data folder", FontWeight="bold");
            obj.UI.dataDir = uieditfield(top, Value="", ValueChangedFcn=@(~, ~) obj.edited());
            uibutton(top, Text="Browse...", ButtonPushedFcn=@(~, ~) obj.browse());
            uilabel(top, Text="");

            % wiring table: one row per amplifier channel
            hdr = ["Use", "Primary output → AI", "AI mode", "Secondary output → AI", "AI mode", ...
                "Command ← AO", "VC sens. (mV/V)", "IC sens. (pA/V)"];
            tbl = uigridlayout(top, [1 + numel(obj.Channels), numel(hdr)], ...
                ColumnWidth={110, 150, 170, 170, 170, 120, 120, 120}, RowHeight=repmat({24}, 1, 1 + numel(obj.Channels)), ...
                Padding=[0 0 0 0], RowSpacing=8);
            tbl.Layout.Row = [6 8]; tbl.Layout.Column = [1 4];
            for h = hdr, uilabel(tbl, Text=h, FontWeight="bold"); end
            obj.Rows = struct("channel", {}, "use", {}, "pri", {}, "priTerm", {}, "sec", {}, "secTerm", {}, "ao", {}, "vc", {}, "ic", {});
            for ch = obj.Channels
                cb = @(~, ~) obj.edited();
                r = struct("channel", ch);
                r.use = uicheckbox(tbl, Text=sprintf("Channel %d", ch), ValueChangedFcn=@(~, ~) obj.useChanged());
                r.pri = uidropdown(tbl, Items="none", ItemsData=-1, ValueChangedFcn=cb);
                r.priTerm = uidropdown(tbl, Items=obj.Terminals, ValueChangedFcn=cb);
                r.sec = uidropdown(tbl, Items="none", ItemsData=-1, ValueChangedFcn=cb);
                r.secTerm = uidropdown(tbl, Items=obj.Terminals, ValueChangedFcn=cb);
                r.ao = uidropdown(tbl, Items="none", ItemsData="", ValueChangedFcn=cb);
                r.vc = uieditfield(tbl, "numeric", Value=20, Limits=[0 Inf], ValueChangedFcn=cb);
                r.ic = uieditfield(tbl, "numeric", Value=400, Limits=[0 Inf], ValueChangedFcn=cb);
                obj.Rows(end+1) = r;
            end
            note = uilabel(top, WordWrap="on", FontColor=[0.35 0.35 0.35], Text= ...
                "Differential: AIn is read against AI(n+8), so AI(n+8) must not be used by anything else. " + ...
                "Read an input single-ended if its negative line is unconnected (it picks up mains noise). " + ...
                "Command sensitivities are Commander's External Command settings; while Commander is " + ...
                "running, its telegraphed value is used instead.");
            note.Layout.Row = 9; note.Layout.Column = [1 4];
            obj.UI.check = uilabel(g, Text="", WordWrap="on", VerticalAlignment="top", FontSize=13);
        end

        function fillBoards(obj, serial)
            d = obj.Devices;
            items = d.Name + "   " + d.Model + "   SN " + d.Serial;
            data = d.Serial;
            if ~ismember(serial, data)
                items(end+1) = "SN " + serial + "   (not connected)"; data(end+1) = serial;
            end
            obj.UI.board.Items = items; obj.UI.board.ItemsData = data;
            obj.UI.board.Value = serial;
            obj.fillLines();
        end

        function fillLines(obj)
            % AI / AO choices from the chosen board (all 32 / 4 if it is not connected)
            k = find(obj.Devices.Serial == string(obj.UI.board.Value), 1);
            if isempty(k)
                ai = "ai" + (0:31); ao = "ao" + (0:3);
                obj.UI.boardInfo.Text = "not connected: lines cannot be checked";
            else
                ai = obj.Devices.AI{k}; ao = obj.Devices.AO{k};
                obj.UI.boardInfo.Text = sprintf("%s: %d AI, %d AO, %d digital lines", obj.Devices.Name(k), ...
                    numel(ai), numel(ao), numel(obj.Devices.Lines{k}));
            end
            aiNum = double(extractAfter(ai, "ai"));
            for row = obj.Rows
                for dd = [row.pri row.sec]
                    v = dd.Value;
                    dd.Items = ["none", upper(ai)]; dd.ItemsData = [-1, aiNum];
                    if ismember(v, dd.ItemsData), dd.Value = v; else, dd.Value = -1; end
                end
                v = string(row.ao.Value);
                row.ao.Items = ["none", upper(ao)]; row.ao.ItemsData = ["", ao];
                if ismember(v, row.ao.ItemsData), row.ao.Value = v; else, row.ao.Value = ""; end
            end
        end

        function enableRows(obj)
            for row = obj.Rows
                set([row.pri row.priTerm row.sec row.secTerm row.ao row.vc row.ic], Enable=row.use.Value);
            end
        end

        %% callbacks
        function edited(obj)
            obj.setDirty(true); obj.check();
        end

        function useChanged(obj)
            obj.enableRows(); obj.edited();
        end

        function boardChanged(obj)
            obj.fillLines(); obj.edited();
        end

        function defaultsPushed(obj)
            obj.setConfig(rigConfig("defaults"));
            obj.setDirty(true);
            obj.status("Built-in defaults. Apply to use them.");
        end

        function loadDialog(obj)
            [f, p] = uigetfile("*.json", "Load rig settings", folderOf(obj.Source));
            obj.focus();
            if isequal(f, 0), return; end
            try
                obj.loadFile(fullfile(p, f));
            catch e
                obj.status("Could not load: " + e.message, true);
            end
        end

        function saveDialog(obj)
            [f, p] = uiputfile("*.json", "Save rig settings as", fullfile(folderOf(obj.Source), "rig.json"));
            obj.focus();
            if isequal(f, 0), return; end
            obj.saveFile(fullfile(p, f));
        end

        function browse(obj)
            d = uigetdir(obj.UI.dataDir.Value, "Data folder");
            obj.focus();
            if ischar(d), obj.UI.dataDir.Value = d; obj.edited(); end
        end

        function setDirty(obj, tf)
            obj.Dirty = tf;
            if tf, obj.UI.apply.Text = "Apply *"; else, obj.UI.apply.Text = "Apply"; end
        end

        function status(obj, msg, isError)
            if nargin < 3, isError = false; end
            obj.UI.status.Text = msg;
            if isError, obj.UI.status.FontColor = [0.8 0.1 0.1]; else, obj.UI.status.FontColor = [0.3 0.3 0.3]; end
        end

        function focus(obj)
            f = ancestor(obj.UI.board, "figure");
            if ~isempty(f), figure(f); end
        end
    end
end

function setAI(dd, v)
if isnan(v) || ~ismember(v, dd.ItemsData), dd.Value = -1; else, dd.Value = v; end
end

function v = aiOf(dd)
v = dd.Value; if v < 0, v = NaN; end
end

function t = terminalOf(c, ai)
t = "Differential";
if ~isnan(ai) && isfield(c.aiTerminal, "ai" + ai), t = c.aiTerminal.("ai" + ai); end
end

function d = folderOf(f)
d = fileparts(f);
if d == "" || ~isfolder(d), d = fileparts(rigSettingsFile()); end
if ~isfolder(d), d = pwd; end
end

classdef EPChart < handle
    %EPCHART Chart-recorder display of a running EPAcquisition: one strip per channel.
    %
    %   f = uifigure;  c = EPChart(f, WindowSeconds=10);
    %   acq.DataAvailableFcn = @(x, first, a) c.addBlock(x, first, a);
    %   acq.start();
    %   c.mark(acq.currentScanEstimate(), "drug on");
    %
    %   Each block is scaled with the channel settings it was recorded at
    %   (EPAcquisition.ChannelHistory), so traces stay in pA / mV across gain
    %   changes, and each new file is marked. The display shows the last
    %   WindowSeconds as a min/max envelope, so no spike is lost to decimation.

    properties
        WindowSeconds (1,1) double {mustBePositive} = 10
        MaxRedrawHz (1,1) double = 10
        Points (1,1) double = 1500          % envelope bins across the window
        AutoY (1,1) logical = true
    end

    properties (SetAccess = private)
        Grid = []
        Axes = gobjects(0)
        Lines = gobjects(0)
        Names = strings(0)
        Units = strings(0)
        LastScan (1,1) double = 0           % absolute scans received so far
    end

    properties (Access = private)
        Parent
        Rate = 1
        Buf = single([])
        Head = 0                            % rows written into Buf (total)
        HistN = 0                           % ChannelHistory entries already seen
        Marks = struct("scan", {}, "label", {}, "h", {})
        LastDraw = []
    end

    methods
        function obj = EPChart(parent, opts)
            arguments
                parent
                opts.WindowSeconds (1,1) double = 10
            end
            obj.Parent = parent;
            obj.WindowSeconds = opts.WindowSeconds;
        end

        function reset(obj)
            %RESET Clear the display (called automatically when a new session starts).
            obj.Buf = single([]); obj.Head = 0; obj.HistN = 0; obj.LastScan = 0;
            for m = obj.Marks, delete(m.h(isgraphics(m.h))); end
            obj.Marks = obj.Marks([]);
            obj.LastDraw = [];
        end

        function addBlock(obj, x, first, acq)
            %ADDBLOCK EPAcquisition.DataAvailableFcn: x is volts, first the block's first scan.
            if first == 0 || isempty(obj.Buf) || first < obj.LastScan, obj.setup(acq, size(x, 2)); end
            h = acq.ChannelHistory;
            if numel(h) ~= obj.HistN
                for j = obj.HistN + 1:numel(h)
                    if h(j).firstScan > 0, obj.mark(h(j).firstScan, "new file", "file"); end
                end
                obj.HistN = numel(h);
                obj.labelAxes(h(end).channels);
            end
            y = obj.scaleBlock(x, first, h);
            n = size(y, 1); N = size(obj.Buf, 1);
            if n >= N
                obj.Buf = y(end - N + 1:end, :); obj.Head = obj.Head + n;
            else
                idx = mod(obj.Head + (0:n - 1), N) + 1;
                obj.Buf(idx, :) = y;
                obj.Head = obj.Head + n;
            end
            obj.LastScan = first + n;
            if isempty(obj.LastDraw) || toc(obj.LastDraw) >= 1 / obj.MaxRedrawHz
                obj.redraw();
            end
        end

        function mark(obj, scan, label, kind)
            %MARK Vertical line at an absolute scan (notes, new files, amplifier changes).
            arguments
                obj
                scan (1,1) double
                label (1,1) string = ""
                kind (1,1) string = "note"
            end
            if isempty(obj.Axes), return; end
            colors = struct("note", [0.85 0.33 0.1], "file", [0.5 0.5 0.5], "amplifier", [0 0.45 0.74], "stim", [0.1 0.6 0.2]);
            if isfield(colors, kind), col = colors.(kind); else, col = [0 0 0]; end
            hs = gobjects(1, numel(obj.Axes));
            for k = 1:numel(obj.Axes)
                lab = ""; if k == 1, lab = label; end
                hs(k) = xline(obj.Axes(k), scan / obj.Rate, "-", lab, Color=col, ...
                    LabelVerticalAlignment="top", LabelOrientation="horizontal", FontSize=9, HitTest="off");
            end
            obj.Marks(end+1) = struct("scan", scan, "label", label, "h", hs);
        end

        function redraw(obj)
            if isempty(obj.Buf) || obj.Head == 0, return; end
            obj.LastDraw = tic;
            N = size(obj.Buf, 1);
            n = min(obj.Head, N);
            if obj.Head <= N
                y = obj.Buf(1:n, :);
            else
                s = mod(obj.Head, N);
                y = obj.Buf([s + 1:N, 1:s], :);
            end
            tEnd = obj.LastScan / obj.Rate;
            bin = max(1, floor(N / obj.Points));
            nb = floor(n / bin);
            y = y(end - nb * bin + 1:end, :);
            t0 = (obj.LastScan - nb * bin) / obj.Rate;
            tb = t0 + ((0:nb - 1)' + 0.5) * bin / obj.Rate;
            tt = reshape([tb tb]', [], 1);
            for k = 1:numel(obj.Lines)
                r = reshape(y(:, k), bin, nb);
                yy = reshape([min(r, [], 1); max(r, [], 1)], [], 1);
                set(obj.Lines(k), XData=tt, YData=yy);
            end
            xl = [tEnd - obj.WindowSeconds, tEnd];
            set(obj.Axes, XLim=xl);
            if obj.AutoY, set(obj.Axes, YLimMode="auto"); end
            old = [obj.Marks.scan] / obj.Rate < xl(1);
            for m = obj.Marks(old), delete(m.h(isgraphics(m.h))); end
            obj.Marks(old) = [];
            drawnow limitrate
        end

        function delete(obj)
            if ~isempty(obj.Grid) && isvalid(obj.Grid), delete(obj.Grid); end
        end
    end

    methods (Access = private)
        function setup(obj, acq, nCh)
            obj.reset();
            obj.Rate = acq.Rate;
            obj.Buf = NaN(max(1, round(obj.WindowSeconds * acq.Rate)), nCh, "single");
            if ~isempty(obj.Grid) && isvalid(obj.Grid), delete(obj.Grid); end
            obj.Grid = uigridlayout(obj.Parent, [nCh 1], RowSpacing=2, Padding=[4 4 4 4]);
            obj.Axes = gobjects(1, nCh); obj.Lines = gobjects(1, nCh);
            for k = 1:nCh
                ax = uiaxes(obj.Grid);
                ax.Layout.Row = k;
                ax.Toolbar.Visible = "on";
                ax.XGrid = "on"; ax.YGrid = "on"; ax.Box = "on";
                ax.FontSize = 10;
                disableDefaultInteractivity(ax);
                if k < nCh, ax.XTickLabel = {}; else, xlabel(ax, "time (s)"); end
                obj.Lines(k) = line(ax, NaN, NaN, Color=[0 0 0], LineWidth=0.5);
                obj.Axes(k) = ax;
            end
            linkaxes(obj.Axes, "x");
        end

        function labelAxes(obj, ch)
            n = min(numel(ch), numel(obj.Axes));
            obj.Names = strings(1, n); obj.Units = strings(1, n);
            for k = 1:n
                c = ch(k); if iscell(ch), c = ch{k}; end
                u = string(c.units); if u == "", u = "0/1"; end
                obj.Names(k) = string(c.name); obj.Units(k) = u;
                lab = sprintf("%s (%s)", c.name, u);
                if string(c.signal) ~= "", lab = sprintf("%s\n%s (%s)", c.name, c.signal, u); end
                ylabel(obj.Axes(k), lab, Interpreter="none");
            end
        end

        function y = scaleBlock(obj, x, first, h)
            % Scale each row with the channel list of the file it was recorded in.
            y = single(x);
            if isempty(h), return; end
            fs = [h.firstScan];
            scans = first + (0:size(x, 1) - 1)';
            for j = find(fs < first + size(x, 1))
                if j < numel(h) && fs(j + 1) <= first, continue; end
                rows = scans >= fs(j);
                if j < numel(h), rows = rows & scans < fs(j + 1); end
                ch = h(j).channels;
                for k = 1:min(numel(ch), size(x, 2))
                    c = ch(k); if iscell(ch), c = ch{k}; end
                    if c.scale ~= 1, y(rows, k) = y(rows, k) * c.scale; end
                end
            end
            obj.Rate = max(obj.Rate, 1);
        end
    end
end

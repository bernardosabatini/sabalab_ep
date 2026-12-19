classdef EPSmartIVView < handle
    %EPSMARTIVVIEW Live results window for a smart IV (EPSmartIV).
    %
    %   v = EPSmartIVView(iv);   v.update(iv);   v.savePNG(file)
    %
    %   Traces overlaid and colored by current, the I-V plot (steady state and
    %   sag peak), the f-I plot, and the summary. Stop ends the run after the
    %   current sweep.

    properties (SetAccess = private)
        Figure = []
        Run = []
    end

    properties (Access = private)
        Ax = struct()
        Text = []
        Status = []
        StopBtn = []
        Drawn (1,1) double = -1
    end

    methods
        function obj = EPSmartIVView(run, opts)
            arguments
                run
                opts.Visible (1,1) logical = true
            end
            obj.Run = run;
            f = uifigure(Name=sprintf("Smart IV: channel %d", run.Channel), Position=[120 80 1100 720], ...
                Visible=opts.Visible);
            obj.Figure = f;
            g = uigridlayout(f, [3 2], RowHeight={"1x", "1x", 28}, ColumnWidth={"1.3x", "1x"});
            obj.Ax.traces = uiaxes(g); obj.Ax.traces.Layout.Row = 1; obj.Ax.traces.Layout.Column = 1;
            title(obj.Ax.traces, "Sweeps"); xlabel(obj.Ax.traces, "ms"); ylabel(obj.Ax.traces, "mV");
            obj.Ax.iv = uiaxes(g); obj.Ax.iv.Layout.Row = 1; obj.Ax.iv.Layout.Column = 2;
            title(obj.Ax.iv, "I–V"); xlabel(obj.Ax.iv, "pA"); ylabel(obj.Ax.iv, "mV");
            obj.Ax.fi = uiaxes(g); obj.Ax.fi.Layout.Row = 2; obj.Ax.fi.Layout.Column = 1;
            title(obj.Ax.fi, "f–I"); xlabel(obj.Ax.fi, "pA"); ylabel(obj.Ax.fi, "spikes/s");
            for a = [obj.Ax.traces obj.Ax.iv obj.Ax.fi], grid(a, "on"); box(a, "on"); end
            obj.Text = uitextarea(g, Editable="off", FontName="Consolas", FontSize=12);
            obj.Text.Layout.Row = 2; obj.Text.Layout.Column = 2;
            obj.Status = uilabel(g, Text="", FontColor=[0 0.4 0.7]);
            obj.Status.Layout.Row = 3; obj.Status.Layout.Column = 1;
            obj.StopBtn = uibutton(g, Text="Stop", ButtonPushedFcn=@(~, ~) obj.stopPushed());
            obj.StopBtn.Layout.Row = 3; obj.StopBtn.Layout.Column = 2;
            obj.update(run);
        end

        function update(obj, run)
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            obj.Status.Text = run.progress();
            if run.State == "idle"
                obj.Status.Text = "Done: " + run.StopReason;
                obj.StopBtn.Text = "Close"; obj.StopBtn.ButtonPushedFcn = @(~, ~) delete(obj.Figure);
            elseif run.State == "stopping"
                obj.StopBtn.Text = "Stopping..."; obj.StopBtn.Enable = "off";
            end
            sw = run.Sweeps;
            if numel(sw) ~= obj.Drawn || run.State == "idle"
                obj.Drawn = numel(sw);
                obj.draw(run);
            end
            drawnow limitrate
        end

        function savePNG(obj, file)
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            drawnow;
            exportapp(obj.Figure, file);
        end

        function delete(obj)
            if ~isempty(obj.Figure) && isvalid(obj.Figure), delete(obj.Figure); end
        end
    end

    methods (Access = private)
        function draw(obj, run)
            sw = run.Sweeps;
            at = obj.Ax.traces; cla(at); hold(at, "on");
            cla(obj.Ax.iv); cla(obj.Ax.fi);
            obj.Text.Value = summaryText(run);
            if isempty(sw), return; end
            I = [sw.I];
            cm = turbo(256);
            lim = [min(I) max(I)]; if diff(lim) == 0, lim = lim + [-1 1]; end
            for k = 1:numel(sw)
                ci = 1 + round(255 * (sw(k).I - lim(1)) / diff(lim));
                plot(at, sw(k).t, sw(k).v, Color=cm(ci, :), LineWidth=0.75);
            end
            hold(at, "off");
            colormap(at, cm); clim(at, lim);
            cb = colorbar(at); cb.Label.String = "pA";
            [Is, o] = sort(I); s = sw(o);
            sub = [s.nSpikes] == 0;
            hold(obj.Ax.iv, "on");
            plot(obj.Ax.iv, Is, [s.Vss], "o-", Color=[0 0.45 0.74], MarkerFaceColor=[0 0.45 0.74], DisplayName="steady state");
            neg = Is < 0 & sub;
            if any(neg)
                plot(obj.Ax.iv, Is(neg), [s(neg).Vpeak], "s--", Color=[0.85 0.33 0.1], DisplayName="sag peak");
            end
            hold(obj.Ax.iv, "off");
            legend(obj.Ax.iv, Location="northwest");
            plot(obj.Ax.fi, Is, [s.rate], "o-", Color=[0.47 0.67 0.19], MarkerFaceColor=[0.47 0.67 0.19]);
        end

        function stopPushed(obj)
            if ~isempty(obj.Run) && isvalid(obj.Run), obj.Run.stop(); end
        end
    end
end

function t = summaryText(run)
t = strings(0, 1);
c = run.Cell;
if isempty(c)
    t(end+1) = "Measuring the cell...";
    return
end
t(end+1) = sprintf("Vrest      %7.1f mV", c.Vrest);
t(end+1) = sprintf("Rin        %7.0f MΩ   (%s)", c.Rin, c.source);
t(end+1) = sprintf("tau        %7.1f ms", c.tau);
t(end+1) = sprintf("Cm         %7.0f pF", c.Cm);
t(end+1) = sprintf("Step       %7g pA  (%g mV), first %+g pA", run.DeltaPA, run.StepMV, run.FirstPA);
s = run.Summary;
if run.State ~= "idle" || ~isfield(s, "rheobasePA")
    t(end+1) = ""; t(end+1) = sprintf("%d sweeps so far", numel(run.Sweeps));
    return
end
t(end+1) = "";
t(end+1) = sprintf("Sag ratio  %7.2f   at %+g pA (peak %.0f, ss %.0f mV)", s.sagRatio, s.sagAtPA, s.sagPeakMV, s.sagSteadyMV);
t(end+1) = sprintf("Rheobase   %7g pA  (between %g and %g)", s.rheobasePA, s.rheobaseBracketPA(1), s.rheobaseBracketPA(2));
t(end+1) = sprintf("Threshold  %7.1f mV", s.threshold);
t(end+1) = sprintf("AP ampl.   %7.1f mV, half-width %.2f ms", s.apAmplitude, s.apHalfWidth);
t(end+1) = sprintf("AHP        %7.1f mV, latency %.0f ms", s.ahp, s.firstLatency);
t(end+1) = sprintf("Max rate   %7.0f Hz at %+g pA", s.maxRateHz, s.maxRateAtPA);
t(end+1) = sprintf("Adaptation %7.2f  (last / first ISI)", s.adaptation);
t(end+1) = "";
t(end+1) = "Stopped: " + run.StopReason;
if run.SavedFile ~= "", t(end+1) = "Saved: " + run.SavedFile; end
end

classdef EPSweepGrabber < handle
    %EPSWEEPGRABBER Cut stimulated sweeps out of a running recording, aligned to the stimulus.
    %
    %   g = EPSweepGrabber();
    %   % in EPAcquisition.DataAvailableFcn:  g.addBlock(x, first, acq)
    %   g.request(scan, nPre, n, chans, modes, steps, @(sweeps, req, acq) ..., info)
    %
    %   After a waveform is played, request() says where its step edge is
    %   expected (scan, an absolute scan from currentScanEstimate), and which
    %   amplifier channels to cut out: nPre samples before the edge and n from
    %   it. Once the data have arrived the callback gets one struct per channel:
    %
    %     channel, mode, step (SI), onset (absolute scan, fractional), aligned,
    %     fs, units ("V" or "A": the primary's), y (primary, SI, nPre + n rows,
    %     row nPre + 1 at the edge), cmdUnits, cmd (the command readout, SI, or
    %     [] if not recorded), request info.
    %
    %   Alignment: the output starts a few to tens of ms after the logged
    %   scan, and its clock is not locked to the recording's. The edge is
    %   found in the amplifier's command readout (the secondary output: Vm in
    %   VC, membrane current in IC) where it crosses half the step, to a
    %   fraction of a sample, and the sweep is resampled so the edge falls
    %   exactly between rows nPre and nPre + 1. Without the readout (or with a
    %   zero step) the logged scan is used, refined in VC by the capacitive
    %   transient.

    properties
        BufferSeconds (1,1) double {mustBePositive} = 6
        SearchBefore (1,1) double = 0.05    % s before the logged scan to look for the edge
        SearchAfter (1,1) double = 0.25     % s after it (the output can start late)
    end

    properties (SetAccess = private)
        LastError = []
        Buf = []                            % recent raw volts, all AI columns
        BufFirst (1,1) double = 0           % absolute scan of Buf(1, :)
        Pending = struct("scan", {}, "nPre", {}, "n", {}, "chans", {}, "modes", {}, "steps", {}, "fcn", {}, "info", {})
    end

    methods
        function obj = EPSweepGrabber(opts)
            arguments
                opts.BufferSeconds (1,1) double = 6
            end
            obj.BufferSeconds = opts.BufferSeconds;
        end

        function request(obj, scan, nPre, n, chans, modes, steps, fcn, info)
            arguments
                obj
                scan (1,1) double
                nPre (1,1) double
                n (1,1) double
                chans (1,:) double
                modes (1,:) string
                steps (1,:) double
                fcn
                info = struct()
            end
            obj.Pending(end+1) = struct("scan", scan, "nPre", nPre, "n", n, "chans", chans, ...
                "modes", modes, "steps", steps, "fcn", fcn, "info", info);
        end

        function clear(obj)
            obj.Pending = obj.Pending([]);
        end

        function tf = isWaiting(obj)
            tf = ~isempty(obj.Pending);
        end

        function addBlock(obj, x, first, acq)
            %ADDBLOCK EPAcquisition.DataAvailableFcn: keep recent data, hand over finished sweeps.
            first = double(first);
            if isempty(obj.Buf) || first ~= obj.BufFirst + size(obj.Buf, 1) || size(obj.Buf, 2) ~= size(x, 2)
                obj.Buf = x; obj.BufFirst = first;
            else
                obj.Buf = [obj.Buf; x];
            end
            keep = round(obj.BufferSeconds * acq.Rate);
            if size(obj.Buf, 1) > keep
                cut = size(obj.Buf, 1) - keep;
                obj.Buf(1:cut, :) = []; obj.BufFirst = obj.BufFirst + cut;
            end
            last = obj.BufFirst + size(obj.Buf, 1);
            k = 1;
            while k <= numel(obj.Pending)
                p = obj.Pending(k);
                if p.scan + p.n + round((obj.SearchAfter + 0.1) * acq.Rate) <= last
                    obj.Pending(k) = [];
                    try
                        s = obj.cut(p, acq);
                        p.fcn(s, p, acq);
                    catch e
                        obj.LastError = e;
                    end
                elseif p.scan - p.nPre - round(obj.SearchBefore * acq.Rate) < obj.BufFirst
                    obj.Pending(k) = [];             % fell out of the buffer
                    obj.LastError = MException("EPSweepGrabber:lost", "A sweep fell out of the buffer before it was complete.");
                else
                    k = k + 1;
                end
            end
        end
    end

    methods (Access = private)
        function out = cut(obj, p, acq)
            fs = acq.Rate;
            h = acq.ChannelHistory;
            ch = h(end).channels;
            if iscell(ch), ch = [ch{:}]; end
            nb = size(obj.Buf, 1);
            out = struct("channel", {}, "mode", {}, "step", {}, "onset", {}, "aligned", {}, "fs", {}, ...
                "units", {}, "y", {}, "cmdUnits", {}, "cmd", {}, "info", {});
            for j = 1:numel(p.chans)
                c = p.chans(j); mode = p.modes(j); stepSI = p.steps(j);
                pri = find([ch.amplifierChannel] == c & startsWith([ch.signal], "primary"), 1);
                if isempty(pri), continue; end
                cmdUnits = "mV"; if mode == "IC", cmdUnits = "pA"; end
                sec = find([ch.amplifierChannel] == c & startsWith([ch.signal], "secondary") & [ch.units] == cmdUnits, 1);
                onset = double(p.scan);
                aligned = "logged scan";
                win = (onset - round(obj.SearchBefore * fs)) : (onset + round(obj.SearchAfter * fs));
                rows = win - obj.BufFirst + 1;
                rows = rows(rows >= 1 & rows <= nb);
                if ~isempty(sec) && stepSI ~= 0 && ~isempty(rows)
                    v = double(obj.Buf(:, sec)) * ch(sec).scale * siPerUnit(ch(sec).units);
                    pre = v(max(1, rows(1) - round(0.02 * fs)):rows(1));
                    base = median(pre);
                    half = base + stepSI / 2;
                    s = sign(stepSI);
                    hit = find(s * (v(rows) - half) > 0, 1);
                    if ~isempty(hit)
                        i = rows(hit); f = 0;
                        if i > 1, f = (half - v(i - 1)) / (v(i) - v(i - 1)); end   % to a fraction of a sample
                        onset = i - 1 + f + obj.BufFirst - 1; aligned = "command readout";
                    end
                elseif mode == "VC" && stepSI ~= 0 && ~isempty(rows)
                    y = double(obj.Buf(rows, pri));
                    dy = sign(stepSI) * diff(y);
                    k = find(dy > 0.5 * max(dy), 1);        % the capacitive transient
                    if ~isempty(k), onset = rows(k + 1) + obj.BufFirst - 1; aligned = "transient"; end
                end
                % resample so the edge sits exactly between rows nPre and nPre + 1
                pos = onset + ((1:p.nPre + p.n)' - p.nPre - 1) - obj.BufFirst + 1;
                if pos(1) < 1 || pos(end) > nb, continue; end
                siP = siPerUnit(ch(pri).units) * ch(pri).scale;
                y = interp1((1:nb)', double(obj.Buf(:, pri)), pos, "linear") * siP;
                cmd = [];
                if ~isempty(sec)
                    cmd = interp1((1:nb)', double(obj.Buf(:, sec)), pos, "linear") * ch(sec).scale * siPerUnit(ch(sec).units);
                end
                units = "V"; if siPerUnit(ch(pri).units) < 1e-6 || endsWith(string(ch(pri).units), "A"), units = "A"; end
                out(end+1) = struct("channel", c, "mode", mode, "step", stepSI, "onset", onset, "aligned", aligned, ...
                    "fs", fs, "units", units, "y", y, "cmdUnits", cmdUnits, "cmd", cmd, "info", p.info); %#ok<AGROW>
            end
        end
    end

    methods (Static)
        function f = siPerUnit(u)
            f = siPerUnit(u);
        end
    end
end

function f = siPerUnit(u)
switch string(u)
    case "pA", f = 1e-12;
    case "nA", f = 1e-9;
    case "mV", f = 1e-3;
    case {"V", "A"}, f = 1;
    otherwise, f = 1;
end
end

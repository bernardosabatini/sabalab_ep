classdef EPSpontRecorder < handle
    %EPSPONTRECORDER Record spontaneous activity on one channel from a running recording, then analyse it.
    %
    %   r = EPSpontRecorder(Acquisition=acq, Channel=2, Seconds=60, Direction="inward", Mode="VC");
    %   r.start();          % feed it: r.addBlock(x, first, acq) from the data callback
    %   ... r.State == "done": r.Summary, r.Files
    %
    %   Collects the channel's primary output (in its recorded units, pA or
    %   mV) for Seconds from now, then finds events (analyzeSpont), writes
    %   <recording>_spontN.json and .png next to the data and logs
    %   "spontaneous" events (start, end with the summary). Nothing is played:
    %   stop the RC check while it records, or its pulses count as events.
    %   DoneFcn(r) runs when it finishes. abort() drops the segment.

    properties
        Acquisition = []
        Channel (1,1) double = 1
        Seconds (1,1) double {mustBePositive} = 60
        Direction (1,1) string = "inward"
        Mode (1,1) string = "VC"
        Holding = []                        % for the summary (mV in VC, pA in IC)
        DoneFcn = []
        SaveResults (1,1) logical = true
    end

    properties (SetAccess = private)
        State (1,1) string = "idle"         % idle | recording | done | aborted | failed
        Summary = struct()
        Events = struct()
        Files = strings(0, 1)
        Message (1,1) string = ""
        Units (1,1) string = ""
        FirstScan (1,1) double = NaN
    end

    properties (Access = private)
        Y = []
        N (1,1) double = 0
        Got (1,1) double = 0
    end

    methods
        function obj = EPSpontRecorder(opts)
            arguments
                opts.?EPSpontRecorder
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function start(obj)
            a = obj.Acquisition;
            if isempty(a) || ~a.IsRunning, error("EPSpontRecorder:recording", "Start recording first."); end
            obj.FirstScan = a.currentScanEstimate() + 1;
            obj.N = round(obj.Seconds * a.Rate);
            obj.Y = NaN(obj.N, 1); obj.Got = 0; obj.Files = strings(0, 1);
            obj.State = "recording";
            obj.Message = sprintf("recording %g s", obj.Seconds);
            a.logEvent("spontaneous", sprintf("ch%d start", obj.Channel), ...
                struct("seconds", obj.Seconds, "direction", obj.Direction, "mode", obj.Mode));
        end

        function abort(obj)
            if obj.State == "recording", obj.State = "aborted"; obj.Y = []; end
        end

        function addBlock(obj, x, first, acq)
            if obj.State ~= "recording", return; end
            first = double(first);
            ch = acq.ChannelHistory(end).channels;
            if iscell(ch), ch = [ch{:}]; end
            pri = find([ch.amplifierChannel] == obj.Channel & startsWith([ch.signal], "primary"), 1);
            if isempty(pri)
                obj.fail(sprintf("channel %d's primary output is not recorded", obj.Channel)); return
            end
            obj.Units = string(ch(pri).units);
            rows = (first:first + size(x, 1) - 1)' - obj.FirstScan + 1;
            use = rows >= 1 & rows <= obj.N;
            if ~any(use), return; end
            obj.Y(rows(use)) = double(x(use, pri)) * ch(pri).scale;
            obj.Got = max(obj.Got, max(rows(use)));
            obj.Message = sprintf("recording: %.0f of %g s", obj.Got / acq.Rate, obj.Seconds);
            if obj.Got >= obj.N, obj.finish(acq); end
        end

        function f = fractionDone(obj)
            f = obj.Got / max(1, obj.N);
        end
    end

    methods (Access = private)
        function finish(obj, acq)
            try
                y = obj.Y; y = fillmissing(y, "previous"); y = fillmissing(y, "next");
                [s, ev] = analyzeSpont(y, acq.Rate, Mode=obj.Mode, Units=obj.Units, ...
                    Direction=obj.Direction, Holding=obj.Holding);
                s.channel = obj.Channel; s.firstScan = obj.FirstScan;
                obj.Summary = s; obj.Events = ev;
                acq.writeEvent(obj.FirstScan + obj.N, "spontaneous", sprintf("ch%d end", obj.Channel), s);
                if obj.SaveResults && string(acq.CurrentFile) ~= ""
                    [d, n] = fileparts(string(acq.CurrentFile));
                    k = 1;
                    while isfile(fullfile(d, sprintf("%s_spont%d.json", n, k))), k = k + 1; end
                    base = fullfile(d, sprintf("%s_spont%d", n, k));
                    writeJson(base + ".json", s);
                    plotSpont(y, acq.Rate, s, ev, base + ".png");
                    obj.Files = [base + ".json"; base + ".png"];
                end
                obj.State = "done";
                obj.Message = sprintf("done: %s", describe(s));
            catch e
                obj.fail("analysis: " + e.message); return
            end
            obj.Y = [];
            if ~isempty(obj.DoneFcn), try, obj.DoneFcn(obj); catch, end, end
        end

        function fail(obj, msg)
            obj.State = "failed"; obj.Message = msg; obj.Y = [];
            if ~isempty(obj.DoneFcn), try, obj.DoneFcn(obj); catch, end, end
        end
    end
end

function writeJson(file, s)
fid = fopen(file, "w");
if fid < 0, error("EPSpontRecorder:save", "Cannot write %s", file); end
fprintf(fid, "%s", jsonencode(s, PrettyPrint=true));
fclose(fid);
end

function t = describe(s)
t = "";
for d = ["inward", "outward"]
    if isfield(s, d)
        t = t + sprintf("%s %d events (%.2f Hz, median %.1f %s) ", d, s.(d).count, s.(d).frequencyHz, ...
            s.(d).amplitudeMedian, s.units);
    end
end
t = strtrim(t);
end

classdef EPAcquisition < handle
    %EPACQUISITION Continuous acquisition of analog + digital inputs, streamed to disk.
    %
    %   acq = EPAcquisition(SaveDir="D:\data\cell1");
    %   acq.AIChannels = 0:2;  acq.AINames = ["Im","Vm","aux"];
    %   acq.DILines = "port0/line0:2";
    %   acq.start();          % runs until stop(), writing every block to disk
    %   acq.newFile();        % roll over to a new file with no gap in the data
    %   acq.logEvent("note", "drug on");
    %   acq.stop();
    %
    %   All channels are sampled on one hardware clock. Each block delivered by
    %   the driver is written straight to <name>.bin as single-precision volts
    %   (digital lines as 0/1), interleaved scan by scan. A <name>.json sidecar
    %   describes the layout, and <session>_events.jsonl records events against
    %   the absolute scan index, which runs on across file rollovers.
    %   Read files back with readEPData and readEPEvents.
    %
    %   Note: the toolbox hands data over in whole blocks (BlockSeconds), so on
    %   stop() up to one block of the most recent data is not delivered.
    %   Recording is gap-free while running, including across newFile().

    properties
        DeviceSerial (1,1) string = rigConfig().niSerial  % board to use; Device is looked up from it
        Device (1,1) string = "Dev1"                    % used only if DeviceSerial is ""
        Rate (1,1) double {mustBePositive} = 10000      % scans/s
        AIChannels (1,:) double = 0:2                   % ai numbers
        AINames (1,:) string = ["ai0","ai1","ai2"]
        AIRange (1,2) double = [-10 10]                 % volts
        AITerminalConfig (1,1) string = ""              % "" = driver default, else "Differential"/"SingleEnded"/...
        AIScale (1,:) double = []                       % units per volt; [] = 1
        AIUnits (1,:) string = string.empty             % e.g. "pA","mV"; [] = "V"
        DILines (1,:) string = string.empty             % e.g. "port0/line0:2" or ["port0/line0","port0/line5"]
        DINames (1,:) string = string.empty

        SaveDir (1,1) string = pwd
        BaseName (1,1) string = "ep"
        BlockSeconds (1,1) double {mustBePositive} = 0.1

        % Optional hook for display/analysis: f(block, firstScan, acq), where
        % block is nScans x nChannels (volts, unscaled). Errors in the hook are
        % reported but never stop acquisition or saving.
        DataAvailableFcn = []

        % Optional object with a getState() method (e.g. MultiClamp700B);
        % its state is stored in each file's metadata. If it also has
        % outputScales(), the AI channels wired to its primary (AmplifierAI)
        % and secondary (AmplifierSecondaryAI) outputs are scaled
        % automatically (pA for currents, mV for potentials), and the amplifier
        % is polled every AmplifierPollSeconds: when mode, signal, gain or
        % feedback resistor changes, an "amplifier" event is logged and a new
        % file is started, so every file has a single scale.
        Amplifier = []
        AmplifierAI (1,1) double = rigConfig().aiCurrent
        AmplifierSecondaryAI (1,1) double = rigConfig().aiSecondary
        AmplifierPollSeconds (1,1) double = 1

        Verbose (1,1) logical = true
    end

    properties (SetAccess = private)
        IsRunning (1,1) logical = false
        ScansAcquired (1,1) double = 0       % total scans written this session
        SessionName (1,1) string = ""
        CurrentFile (1,1) string = ""
        FileIndex (1,1) double = 0
        SessionStart datetime = NaT
        LastError = []
    end

    properties (Access = private)
        Daq = []
        Fid = -1
        EventFid = -1
        FileFirstScan = 0
        FileStart datetime = NaT
        RolloverPending = false
        RolloverNote = ""
        HookErrorCount = 0
        LastBlockTic = []
        AmpKey = ""
        AmpScale = [NaN NaN]                 % [primary secondary]
        AmpUnits = ["" ""]
        AmpSignal = ["" ""]
        LastPollTic = []
        AmpPollFailed = false
    end

    methods
        function obj = EPAcquisition(opts)
            arguments
                opts.?EPAcquisition
            end
            for f = string(fieldnames(opts))'
                obj.(f) = opts.(f);
            end
        end

        function start(obj)
            if obj.IsRunning, error("EPAcquisition:running", "Already running."); end
            if ~isfolder(obj.SaveDir), mkdir(obj.SaveDir); end

            obj.Daq = obj.buildDaq();
            obj.ScansAcquired = 0;
            obj.FileIndex = 0;
            obj.LastError = [];
            obj.HookErrorCount = 0;
            obj.LastBlockTic = [];
            obj.SessionStart = datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS");
            obj.SessionName = obj.BaseName + "_" + string(obj.SessionStart, "yyyyMMdd_HHmmss");

            obj.EventFid = fopen(fullfile(obj.SaveDir, obj.SessionName + "_events.jsonl"), "a");
            obj.AmpKey = ""; obj.AmpPollFailed = false;
            obj.pollAmplifier();
            obj.openFile("");
            obj.writeEvent(0, "start", "", struct("rate", obj.Rate));

            obj.Daq.ScansAvailableFcnCount = max(1, round(obj.Rate * obj.BlockSeconds));
            obj.Daq.ScansAvailableFcn = @(src, ~) obj.onScans(src);
            obj.Daq.ErrorOccurredFcn = @(~, evt) obj.onError(evt);
            start(obj.Daq, "continuous");
            obj.IsRunning = true;
            obj.say("Acquiring %d AI + %d DI at %g Hz -> %s", numel(obj.AIChannels), ...
                obj.numDI(), obj.Rate, obj.CurrentFile);
        end

        function stop(obj)
            if ~obj.IsRunning && isempty(obj.Daq), return; end
            if ~isempty(obj.Daq) && isvalid(obj.Daq)
                stop(obj.Daq);
                obj.drain(obj.Daq);                 % write whatever is left in the buffer
                obj.Daq.ScansAvailableFcn = [];
                obj.Daq.ErrorOccurredFcn = [];
            end
            obj.IsRunning = false;
            obj.writeEvent(obj.ScansAcquired, "stop", "", struct());
            obj.closeFile();
            if obj.EventFid > 0, fclose(obj.EventFid); obj.EventFid = -1; end
            delete(obj.Daq); obj.Daq = [];
            obj.say("Stopped after %d scans (%.1f s).", obj.ScansAcquired, obj.ScansAcquired / obj.Rate);
        end

        function newFile(obj, note)
            %NEWFILE Start a new data file at the next block boundary. No scans are lost.
            arguments
                obj
                note (1,1) string = ""
            end
            if ~obj.IsRunning, error("EPAcquisition:notRunning", "Not running."); end
            obj.RolloverNote = note;
            obj.RolloverPending = true;
        end

        function logEvent(obj, type, label, details)
            %LOGEVENT Record an event against the current scan count (software-timed,
            %   a few ms of jitter; use a recorded marker line for exact timing).
            arguments
                obj
                type (1,1) string
                label (1,1) string = ""
                details struct = struct()
            end
            obj.writeEvent(obj.currentScanEstimate(), type, label, details);
        end

        function writeEvent(obj, scan, type, label, details)
            %WRITEEVENT Record an event at a known scan index.
            if obj.EventFid < 0, return; end
            ev.scan = scan;
            ev.time_s = ev.scan / obj.Rate;
            ev.wallclock = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS"));
            ev.file = obj.CurrentFile;
            ev.type = type;
            ev.label = label;
            ev.details = details;
            fprintf(obj.EventFid, "%s\n", jsonencode(ev));
        end

        function n = currentScanEstimate(obj)
            %CURRENTSCANESTIMATE Scans acquired by hardware so far (includes those not yet written).
            %   Interpolates from the wall-clock time of the last delivered block,
            %   so it is good to a few ms rather than to one block.
            n = obj.ScansAcquired;
            if obj.IsRunning && ~isempty(obj.LastBlockTic)
                n = obj.ScansAcquired + round(toc(obj.LastBlockTic) * obj.Rate);
            end
        end

        function delete(obj)
            try, obj.stop(); catch, end
        end
    end

    methods (Access = private)
        function d = buildDaq(obj)
            if obj.DeviceSerial ~= "", obj.Device = findNIDevice(obj.DeviceSerial); end
            d = daq("ni");
            d.Rate = obj.Rate;
            for k = 1:numel(obj.AIChannels)
                ch = addinput(d, obj.Device, obj.AIChannels(k), "Voltage");
                ch.Range = obj.AIRange;
                if obj.AITerminalConfig ~= "", ch.TerminalConfig = obj.AITerminalConfig; end
            end
            for k = 1:numel(obj.DILines)
                addinput(d, obj.Device, obj.DILines(k), "Digital");
            end
            if abs(d.Rate - obj.Rate) > 1e-6
                warning("EPAcquisition:rate", "Requested %g Hz, device runs at %g Hz.", obj.Rate, d.Rate);
                obj.Rate = d.Rate;
            end
        end

        function n = numDI(obj)
            if isempty(obj.Daq), n = 0; return; end
            n = numel(obj.Daq.Channels) - numel(obj.AIChannels);
        end

        function onScans(obj, src)
            try
                obj.drain(src);
            catch e
                obj.LastError = e;
                warning("EPAcquisition:write", "Write failed: %s", e.message);
            end
        end

        function drain(obj, src)
            n = src.NumScansAvailable;
            if n == 0
                if obj.RolloverPending, obj.rollover(); end
                return
            end
            x = read(src, n, "OutputFormat", "Matrix");
            obj.LastBlockTic = tic;
            first = obj.ScansAcquired;
            fwrite(obj.Fid, single(x)', "single");
            obj.ScansAcquired = first + size(x, 1);
            if ~isempty(obj.LastPollTic) && toc(obj.LastPollTic) >= obj.AmplifierPollSeconds
                if obj.pollAmplifier()
                    obj.RolloverNote = "amplifier changed: " + obj.AmpKey;
                    obj.RolloverPending = true;
                end
            end
            if obj.RolloverPending, obj.rollover(); end
            if ~isempty(obj.DataAvailableFcn)
                try
                    obj.DataAvailableFcn(x, first, obj);
                catch e
                    obj.HookErrorCount = obj.HookErrorCount + 1;
                    if obj.HookErrorCount <= 3
                        warning("EPAcquisition:hook", "DataAvailableFcn error (saving continues): %s", e.message);
                    end
                end
            end
        end

        function changed = pollAmplifier(obj)
            %POLLAMPLIFIER Refresh the amplifier channel's scale; true if it changed.
            changed = false;
            if isempty(obj.Amplifier) || ~ismethod(obj.Amplifier, "outputScales"), return; end
            obj.LastPollTic = tic;
            try
                [sc, key] = obj.Amplifier.outputScales();
                s = [sc.primary.scale sc.secondary.scale];
                u = [sc.primary.units sc.secondary.units];
                sig = [sc.primary.signal sc.secondary.signal];
            catch e
                if ~obj.AmpPollFailed
                    warning("EPAcquisition:amp", "Amplifier poll failed (recording continues): %s", e.message);
                    obj.AmpPollFailed = true;
                end
                return
            end
            obj.AmpPollFailed = false;
            if key ~= obj.AmpKey
                changed = obj.AmpKey ~= "";      % first poll is not a change
                obj.AmpKey = key; obj.AmpScale = s; obj.AmpUnits = u; obj.AmpSignal = sig;
                if changed
                    obj.writeEvent(obj.ScansAcquired, "amplifier", key, ...
                        struct("scale", s, "units", u, "signal", sig));
                end
            end
        end

        function rollover(obj)
            obj.RolloverPending = false;
            obj.closeFile();
            obj.openFile(obj.RolloverNote);
            obj.writeEvent(obj.ScansAcquired, "newfile", obj.RolloverNote, struct());
            obj.say("New file at scan %d -> %s", obj.ScansAcquired, obj.CurrentFile);
        end

        function openFile(obj, note)
            obj.FileIndex = obj.FileIndex + 1;
            name = sprintf("%s_%03d", obj.SessionName, obj.FileIndex);
            obj.CurrentFile = fullfile(obj.SaveDir, name + ".bin");
            obj.Fid = fopen(obj.CurrentFile, "w");
            if obj.Fid < 0, error("EPAcquisition:open", "Cannot open %s", obj.CurrentFile); end
            obj.FileFirstScan = obj.ScansAcquired;
            obj.FileStart = datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS");
            obj.writeMeta(note, false);
        end

        function closeFile(obj)
            if obj.Fid < 0, return; end
            fclose(obj.Fid); obj.Fid = -1;
            obj.writeMeta("", true);
        end

        function writeMeta(obj, note, final)
            jsonFile = replace(obj.CurrentFile, ".bin", ".json");
            if final && isfile(jsonFile)
                m = jsondecode(fileread(jsonFile));
            else
                m = obj.baseMeta();
                m.note = note;
            end
            if final
                m.nScans = obj.ScansAcquired - obj.FileFirstScan;
                m.stopTime = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS"));
                m.complete = true;
            end
            fid = fopen(jsonFile, "w");
            fprintf(fid, "%s", jsonencode(m, PrettyPrint=true));
            fclose(fid);
        end

        function m = baseMeta(obj)
            m.format = "sabalab_ep";
            m.formatVersion = 1;
            m.dataType = "single";
            m.layout = "interleaved: scan-major, one value per channel per scan";
            m.device = obj.Device;
            m.deviceSerial = obj.DeviceSerial;
            m.rate = obj.Rate;
            m.session = obj.SessionName;
            m.fileIndex = obj.FileIndex;
            m.firstScan = obj.FileFirstScan;          % absolute scan index of the first scan in this file
            m.sessionStart = string(obj.SessionStart);
            m.fileStart = string(obj.FileStart);
            m.nScans = [];                             % filled when the file closes; until then use file size
            m.complete = false;
            m.channels = obj.channelInfo();
            m.amplifier = [];
            if ~isempty(obj.Amplifier)
                try
                    m.amplifier = obj.Amplifier.getState();
                catch e
                    m.amplifier = struct("error", e.message);
                end
            end
        end

        function c = channelInfo(obj)
            nAI = numel(obj.AIChannels);
            c = struct("name", {}, "type", {}, "source", {}, "scale", {}, "units", {}, "range", {}, "signal", {});
            ampAI = [obj.AmplifierAI obj.AmplifierSecondaryAI];
            for k = 1:nAI
                scale = pick(obj.AIScale, k, 1);
                units = pick(obj.AIUnits, k, "V");
                signal = "";
                j = find(ampAI == obj.AIChannels(k), 1);
                if ~isempty(j) && ~isnan(obj.AmpScale(j))
                    % from the amplifier's live state
                    scale = obj.AmpScale(j); units = obj.AmpUnits(j);
                    signal = ["primary " "secondary "] + obj.AmpSignal(j);
                    signal = signal(j);
                end
                c(end+1) = struct( ...
                    "name", pick(obj.AINames, k, "ai" + obj.AIChannels(k)), ...
                    "type", "analog", ...
                    "source", obj.Device + "/ai" + obj.AIChannels(k), ...
                    "scale", scale, ...
                    "units", units, ...
                    "range", obj.AIRange, ...
                    "signal", signal); %#ok<AGROW>
            end
            chans = obj.Daq.Channels;
            for k = nAI+1:numel(chans)
                j = k - nAI;
                c(end+1) = struct( ...
                    "name", pick(obj.DINames, j, string(chans(k).ID)), ...
                    "type", "digital", ...
                    "source", obj.Device + "/" + string(chans(k).ID), ...
                    "scale", 1, "units", "", "range", [0 1], "signal", ""); %#ok<AGROW>
            end
        end

        function onError(obj, evt)
            obj.LastError = evt.Error;
            warning("EPAcquisition:daq", "DAQ error: %s", evt.Error.message);
            try, obj.logEvent("error", string(evt.Error.message), struct()); catch, end
            try, obj.stop(); catch, end
        end

        function say(obj, varargin)
            if obj.Verbose, fprintf("[EPAcquisition] " + varargin{1} + "\n", varargin{2:end}); end
        end
    end
end

function v = pick(arr, k, default)
    if numel(arr) >= k, v = arr(k); else, v = default; end
end

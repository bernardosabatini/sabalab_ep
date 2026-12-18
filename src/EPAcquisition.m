classdef EPAcquisition < handle
    %EPACQUISITION Continuous acquisition of analog + digital inputs, streamed to disk.
    %
    %   acq = EPAcquisition(SaveDir="D:\data\cell1");
    %   acq.AIChannels = 0:2;  acq.AINames = ["Im","Vm","aux"];
    %   acq.DILines = "port0/line0:2";
    %   acq.Amplifier = openRigAmplifiers();   % optional: scale + track the MultiClamp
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
    %   Amplifier tracking. With Amplifier set (one MultiClamp700B or an array,
    %   e.g. both channels), the AI channels wired to each amplifier's primary
    %   and secondary outputs are scaled from its live state (pA for currents,
    %   mV for potentials), and every settings change is logged as an
    %   "amplifier" event listing each setting's old and new value:
    %     - changes made through this program (MultiClamp700B.set/run/...,
    %       MultiClampPanel) are caught the moment they are made (source
    %       "interface");
    %     - changes made in MultiClamp Commander are found through Commander's
    %       telegraphs, checked every block (AmplifierPollSeconds) for every
    %       channel: mode, signals, gains, low-pass and whole-cell changes.
    %       Settings Commander does not telegraph (high-pass, holding, other
    %       compensation) are re-read every AmplifierFullPollSeconds on the
    %       channel the SDK already has selected; reading another channel
    %       would switch Commander's visible tab (source "commander").
    %   A change to anything that alters what an output means (mode, signal,
    %   gain, low/high-pass filter, feedback resistor) starts a new file at
    %   that scan, so every file has one scale and one filter setting.
    %
    %   Note: the toolbox hands data over in whole blocks (BlockSeconds), so on
    %   stop() up to one block of the most recent data is not delivered.
    %   Recording is gap-free while running, including across new files.

    properties
        % Board to use, by serial: "rig" = rigConfig().niSerial when started; "" = use Device
        DeviceSerial (1,1) string = "rig"
        Device (1,1) string = "Dev1"                    % NI-DAQmx name, looked up from DeviceSerial
        Rate (1,1) double {mustBePositive} = 10000      % scans/s
        AIChannels (1,:) double = 0:2                   % ai numbers
        AINames (1,:) string = ["ai0","ai1","ai2"]
        AIRange (1,2) double = [-10 10]                 % volts
        % "Differential"/"SingleEnded"/"SingleEndedNonReferenced"; one for all AIs or one per AI.
        % "" = rigConfig().aiTerminal for that AI, else the driver default (Differential).
        AITerminalConfig (1,:) string = ""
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

        % Amplifier(s): a MultiClamp700B, an array of them, or any object with
        % getState() (stored in metadata only). See the class help.
        Amplifier = []
        % AI wired to each amplifier's primary / secondary output, one entry per
        % amplifier (NaN = not recorded). [] = from rigConfig by amplifier channel.
        AmplifierAI (1,:) double = []
        AmplifierSecondaryAI (1,:) double = []
        AmplifierPollSeconds (1,1) double = 0.1         % check telegraphs (signal, gain, filters, mode)
        AmplifierFullPollSeconds (1,1) double = 1       % everything else, selected channel only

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
        SerialInUse (1,1) string = ""        % board serial resolved at start
        % Channel list (name, scale, units, signal, ...) of each file, with the
        % absolute scan it starts at: struct array firstScan, file, channels.
        % Lets a display scale each block with the settings it was recorded at.
        ChannelHistory = struct("firstScan", {}, "file", {}, "channels", {})
    end

    properties (Access = private)
        Daq = []
        Fid = -1
        EventFid = -1
        FileFirstScan = 0
        FileStart datetime = NaT
        FileNote = ""
        RollQ = struct("scan", {}, "note", {})   % pending new files, by absolute scan
        HookErrorCount = 0
        LastBlockTic = []
        StartTic = []
        Lag = []                                 % recent callback lags (scans): hardware count vs wall clock
        Amps = struct([])                        % per amplifier: ai, state, scale, units, signal
        AmpListeners = {}
        LastPollTic = []
        LastFullPollTic = []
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
            obj.ChannelHistory = obj.ChannelHistory([]);
            obj.LastBlockTic = []; obj.StartTic = []; obj.Lag = [];
            obj.RollQ = obj.RollQ([]);
            obj.SessionStart = datetime("now", "Format", "yyyy-MM-dd HH:mm:ss.SSS");
            obj.SessionName = obj.BaseName + "_" + string(obj.SessionStart, "yyyyMMdd_HHmmss");

            obj.EventFid = fopen(fullfile(obj.SaveDir, obj.SessionName + "_events.jsonl"), "a");
            obj.setupAmplifiers();
            obj.openFile("");
            obj.writeEvent(0, "start", "", struct("rate", obj.Rate));

            obj.Daq.ScansAvailableFcnCount = max(1, round(obj.Rate * obj.BlockSeconds));
            obj.Daq.ScansAvailableFcn = @(src, ~) obj.onScans(src);
            obj.Daq.ErrorOccurredFcn = @(~, evt) obj.onError(evt);
            start(obj.Daq, "continuous");
            obj.StartTic = tic;
            obj.IsRunning = true;
            obj.say("Acquiring %d AI + %d DI at %g Hz -> %s", numel(obj.AIChannels), ...
                obj.numDI(), obj.Rate, obj.CurrentFile);
        end

        function stop(obj)
            if ~obj.IsRunning && isempty(obj.Daq), return; end
            cellfun(@delete, obj.AmpListeners); obj.AmpListeners = {};
            if ~isempty(obj.Daq) && isvalid(obj.Daq)
                stop(obj.Daq);
                obj.drain(obj.Daq);                 % write whatever is left in the buffer
                obj.Daq.ScansAvailableFcn = [];
                obj.Daq.ErrorOccurredFcn = [];
            end
            obj.IsRunning = false;
            obj.RollQ = obj.RollQ([]);
            obj.writeEvent(obj.ScansAcquired, "stop", "", struct());
            obj.closeFile();
            if obj.EventFid > 0, fclose(obj.EventFid); obj.EventFid = -1; end
            delete(obj.Daq); obj.Daq = [];
            obj.say("Stopped after %d scans (%.1f s).", obj.ScansAcquired, obj.ScansAcquired / obj.Rate);
        end

        function newFile(obj, note)
            %NEWFILE Start a new data file now (at the current scan). No scans are lost.
            arguments
                obj
                note (1,1) string = ""
            end
            if ~obj.IsRunning, error("EPAcquisition:notRunning", "Not running."); end
            obj.queueRollover(obj.currentScanEstimate(), note);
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
            %   Wall-clock time since start, less the smallest delay seen
            %   between the hardware acquiring a block and MATLAB being told
            %   (over the last 100 blocks, which also follows clock drift).
            %   The delay can only be overestimated, so its minimum is close
            %   to the true one: the estimate stays good to a few ms even when
            %   callbacks run late because MATLAB is busy (e.g. drawing).
            %   The first blocks arrive late and in a burst, so the floor is
            %   only trusted after 30 blocks; until then, time since start.
            n = obj.ScansAcquired;
            if ~obj.IsRunning || isempty(obj.StartTic), return; end
            n = round(toc(obj.StartTic) * obj.Rate);
            if numel(obj.Lag) >= 30, n = round(n - min(obj.Lag));      % steady callbacks: trust the floor
            elseif ~isempty(obj.Lag), n = round(n - min(0, min(obj.Lag))); end   % first blocks come in a burst, late
            n = max(n, double(obj.ScansAcquired));
        end

        function delete(obj)
            try, obj.stop(); catch, end
        end
    end

    methods (Access = private)
        function d = buildDaq(obj)
            ser = obj.DeviceSerial;
            if ser == "rig", ser = rigConfig().niSerial; end
            if ser ~= "", obj.Device = findNIDevice(ser); end
            obj.SerialInUse = ser;
            d = daq("ni");
            d.Rate = obj.Rate;
            for k = 1:numel(obj.AIChannels)
                ch = addinput(d, obj.Device, obj.AIChannels(k), "Voltage");
                ch.Range = obj.AIRange;
                tc = pick(obj.AITerminalConfig, k, "");
                if numel(obj.AITerminalConfig) == 1, tc = obj.AITerminalConfig; end
                if tc == "", tc = aiTerminalConfig(obj.AIChannels(k)); end
                if tc ~= "", ch.TerminalConfig = tc; end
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
            if ~isempty(obj.StartTic)        % for currentScanEstimate
                lag = toc(obj.StartTic) * obj.Rate - (obj.ScansAcquired + src.NumScansAvailable);
                obj.Lag = [obj.Lag(max(1, end - 98):end) lag];
            end
            try
                obj.drain(src);
            catch e
                obj.LastError = e;
                warning("EPAcquisition:write", "Write failed: %s", e.message);
            end
        end

        function drain(obj, src)
            n = src.NumScansAvailable;
            if n == 0, return; end
            x = read(src, n, "OutputFormat", "Matrix");
            obj.LastBlockTic = tic;
            first = obj.ScansAcquired;
            if ~isempty(obj.LastPollTic) && toc(obj.LastPollTic) >= obj.AmplifierPollSeconds
                % a Commander change happened somewhere since the last poll; split at the end of this block
                full = toc(obj.LastFullPollTic) >= obj.AmplifierFullPollSeconds;
                obj.pollAmplifiers(first + n, full);
            end
            obj.writeBlock(x, first);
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

        function writeBlock(obj, x, first)
            % Write a block, starting new files at any queued scans that fall inside it.
            n = size(x, 1); done = 0;
            while ~isempty(obj.RollQ) && obj.RollQ(1).scan <= first + n
                k = min(max(obj.RollQ(1).scan - first, done), n);   % rows before the split
                fwrite(obj.Fid, single(x(done+1:k, :))', "single");
                obj.ScansAcquired = first + k; done = k;
                note = obj.RollQ(1).note; obj.RollQ(1) = [];
                obj.rollover(note);
            end
            fwrite(obj.Fid, single(x(done+1:n, :))', "single");
            obj.ScansAcquired = first + n;
        end

        function queueRollover(obj, scan, note)
            scan = max(scan, obj.ScansAcquired);
            q = obj.RollQ;
            q(end+1) = struct("scan", scan, "note", note);
            [~, i] = sort([q.scan]);
            obj.RollQ = q(i);
        end

        %% amplifiers
        function setupAmplifiers(obj)
            obj.Amps = struct([]); obj.AmpPollFailed = false;
            obj.LastPollTic = []; obj.LastFullPollTic = [];
            amps = obj.Amplifier;
            if isempty(amps), return; end
            cfg = rigConfig();
            for k = 1:numel(amps)
                a = amps(k);
                ai = [NaN NaN];
                if isprop(a, "Channel")
                    j = find([cfg.amp.channel] == a.Channel, 1);
                    if ~isempty(j), ai = [cfg.amp(j).aiPrimary cfg.amp(j).aiSecondary]; end
                end
                if numel(obj.AmplifierAI) >= k, ai(1) = obj.AmplifierAI(k); end
                if numel(obj.AmplifierSecondaryAI) >= k, ai(2) = obj.AmplifierSecondaryAI(k); end
                s = struct("ai", ai, "state", struct(), "scale", [NaN NaN], ...
                    "units", ["" ""], "signal", ["" ""], "tracked", ismethod(a, "recordingState"), "tgCount", 0);
                if isempty(obj.Amps), obj.Amps = s; else, obj.Amps(k) = s; end
                if s.tracked
                    obj.readAmp(k);
                    if ismethod(a, "telegraphCount"), obj.Amps(k).tgCount = a.telegraphCount(); end
                    obj.AmpListeners{end+1} = addlistener(a, "SettingsChanged", ...
                        @(~, ~) obj.onAmpChanged(k));
                end
            end
            obj.LastPollTic = tic; obj.LastFullPollTic = tic;
        end

        function changes = readAmp(obj, k)
            % Re-read amplifier k in full; return the settings that differ from last time.
            a = obj.Amplifier(k);
            st = a.getAll();
            try, st.feedbackOhms = a.getFeedbackResistor(); catch, st.feedbackOhms = NaN; end
            changes = diffStates(obj.Amps(k).state, st);
            obj.Amps(k).state = st;
            sc = a.outputScales();
            obj.Amps(k).scale = [sc.primary.scale sc.secondary.scale];
            obj.Amps(k).units = [sc.primary.units sc.secondary.units];
            obj.Amps(k).signal = [sc.primary.signal sc.secondary.signal];
        end

        function onAmpChanged(obj, k)
            % A change made through this program: record it at the current scan.
            if ~obj.IsRunning, return; end
            try
                obj.handleChanges(k, obj.readAmp(k), obj.currentScanEstimate(), "interface");
            catch e
                warning("EPAcquisition:amp", "Amplifier read failed (recording continues): %s", e.message);
            end
        end

        function pollAmplifiers(obj, scan, full)
            % Find changes made in Commander (or on the amplifier itself).
            %   With telegraphs (normal case) a new packet for a channel means its
            %   mode, signals, gains, low-pass or whole-cell compensation changed:
            %   only then is it re-read, which selects it (and shows its tab in
            %   Commander). Settings Commander does not telegraph (high-pass,
            %   holding, other compensation) are re-read every full poll on the
            %   channel that is already selected, so polling never switches tabs.
            %   Without telegraphs, the selected channel's recording settings are
            %   read every poll.
            obj.LastPollTic = tic;
            if full, obj.LastFullPollTic = tic; end
            for k = 1:numel(obj.Amps)
                if ~obj.Amps(k).tracked, continue; end
                try
                    a = obj.Amplifier(k);
                    n = 0;
                    if ismethod(a, "telegraphCount"), n = a.telegraphCount(); end
                    selected = numel(obj.Amps) == 1 || ~ismethod(a, "isSelected") || a.isSelected();
                    if n > 0 && n ~= obj.Amps(k).tgCount
                        obj.Amps(k).tgCount = n;                 % Commander reported a change
                    elseif ~selected
                        continue
                    elseif full
                        % untelegraphed settings, on the channel already selected
                    elseif n == 0
                        rec = a.recordingState();               % no telegraphs: cheap check
                        if isempty(diffStates(obj.Amps(k).state, rec)), continue; end
                    else
                        continue
                    end
                    obj.handleChanges(k, obj.readAmp(k), scan, "commander");
                    obj.AmpPollFailed = false;
                catch e
                    if ~obj.AmpPollFailed
                        warning("EPAcquisition:amp", "Amplifier poll failed (recording continues): %s", e.message);
                        obj.AmpPollFailed = true;
                    end
                end
            end
        end

        function handleChanges(obj, k, changes, scan, source)
            if isempty(changes), return; end
            a = obj.Amplifier(k);
            ch = a.Channel;
            parts = arrayfun(@(c) c.name + " " + fmt(c.old) + " -> " + fmt(c.new), changes);
            label = sprintf("ch%d %s", ch, strjoin(parts, "; "));
            details = struct("channel", ch, "source", source, "changes", changes, ...
                "scale", obj.Amps(k).scale, "units", obj.Amps(k).units, "signal", obj.Amps(k).signal);
            obj.writeEvent(scan, "amplifier", label, details);
            names = [changes.name];
            if any(ismember(names, ["mode", "feedbackOhms", MultiClamp700B.RecordingSettings]))
                obj.queueRollover(scan, "amplifier changed (" + source + "): " + label);
            end
            obj.say("Amplifier %s at scan %d (%s)", label, scan, source);
        end

        %% files
        function rollover(obj, note)
            if obj.ScansAcquired == obj.FileFirstScan
                % nothing written yet (two changes at one scan): just refresh this file's header
                obj.FileNote = strjoin([obj.FileNote note], " | ");
                obj.writeMeta(obj.FileNote, false);
            else
                obj.closeFile();
                obj.openFile(note);
            end
            obj.writeEvent(obj.ScansAcquired, "newfile", note, struct());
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
            obj.FileNote = note;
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
                h = struct("firstScan", obj.FileFirstScan, "file", obj.CurrentFile, "channels", m.channels);
                if ~isempty(obj.ChannelHistory) && obj.ChannelHistory(end).firstScan == h.firstScan
                    obj.ChannelHistory(end) = h;       % same file, header refreshed
                else
                    obj.ChannelHistory(end+1) = h;
                end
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
            m.deviceSerial = obj.SerialInUse;
            m.rate = obj.Rate;
            m.session = obj.SessionName;
            m.fileIndex = obj.FileIndex;
            m.firstScan = obj.FileFirstScan;          % absolute scan index of the first scan in this file
            m.sessionStart = string(obj.SessionStart);
            m.fileStart = string(obj.FileStart);
            m.nScans = [];                             % filled when the file closes; until then use file size
            m.complete = false;
            m.channels = obj.channelInfo();
            m.amplifier = [];                          % first amplifier (kept for single-channel readers)
            m.amplifiers = {};                         % every amplifier, in Amplifier order
            for k = 1:numel(obj.Amplifier)
                try
                    s = obj.Amplifier(k).getState();
                catch e
                    s = struct("error", e.message);
                end
                m.amplifiers{k} = s;
            end
            if ~isempty(m.amplifiers), m.amplifier = m.amplifiers{1}; end
        end

        function c = channelInfo(obj)
            nAI = numel(obj.AIChannels);
            c = struct("name", {}, "type", {}, "source", {}, "scale", {}, "units", {}, ...
                "range", {}, "terminal", {}, "signal", {}, "amplifierChannel", {});
            for k = 1:nAI
                scale = pick(obj.AIScale, k, 1);
                units = pick(obj.AIUnits, k, "V");
                signal = ""; ampCh = 0;
                for j = 1:numel(obj.Amps)
                    w = find(obj.Amps(j).ai == obj.AIChannels(k), 1);
                    if ~isempty(w) && ~isnan(obj.Amps(j).scale(w))
                        % from the amplifier's live state
                        scale = obj.Amps(j).scale(w); units = obj.Amps(j).units(w);
                        signal = ["primary " "secondary "] + obj.Amps(j).signal(w);
                        signal = signal(w);
                        ampCh = obj.Amplifier(j).Channel;
                        break
                    end
                end
                c(end+1) = struct( ...
                    "name", pick(obj.AINames, k, "ai" + obj.AIChannels(k)), ...
                    "type", "analog", ...
                    "source", obj.Device + "/ai" + obj.AIChannels(k), ...
                    "scale", scale, ...
                    "units", units, ...
                    "range", obj.AIRange, ...
                    "terminal", string(obj.Daq.Channels(k).TerminalConfig), ...
                    "signal", signal, ...
                    "amplifierChannel", ampCh); %#ok<AGROW>
            end
            chans = obj.Daq.Channels;
            for k = nAI+1:numel(chans)
                j = k - nAI;
                c(end+1) = struct( ...
                    "name", pick(obj.DINames, j, string(chans(k).ID)), ...
                    "type", "digital", ...
                    "source", obj.Device + "/" + string(chans(k).ID), ...
                    "scale", 1, "units", "", "range", [0 1], "terminal", "", "signal", "", ...
                    "amplifierChannel", 0); %#ok<AGROW>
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

function ch = diffStates(old, new)
    % Settings whose value differs: struct array name/old/new. Only settings
    % present in both are compared (Commander keeps per-mode settings, so a
    % mode change shows as "mode" plus whatever shared settings changed; new
    % may also be a partial read such as recordingState()).
    ch = struct("name", {}, "old", {}, "new", {});
    if isempty(fieldnames(old)), return; end
    % The SDK reads ZapDuration and BuzzDuration back as garbage (~1e-41) in
    % alternate modes, so they are not tracked.
    skip = ["ZapDuration", "BuzzDuration"];
    for n = string(fieldnames(new))'
        if ~isfield(old, n) || any(n == skip), continue; end
        o = old.(n); v = new.(n);
        if isequaln(o, v), continue; end
        if isnumeric(o) && isnumeric(v) && isscalar(o) && isscalar(v) && abs(o - v) <= 1e-3 * max(abs(o), abs(v))
            continue                                  % read-back jitter (e.g. holding -19.99 vs -20 mV)
        end
        ch(end+1) = struct("name", n, "old", o, "new", v); %#ok<AGROW>
    end
end

function s = fmt(v)
    if isempty(v), s = "-";
    elseif islogical(v), s = string(v);
    elseif isnumeric(v), s = string(sprintf("%.6g", v));
    else, s = string(v);
    end
end

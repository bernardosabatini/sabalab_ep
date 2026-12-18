classdef EPStimulator < handle
    %EPSTIMULATOR Deliver output waveforms on demand while EPAcquisition keeps recording.
    %
    %   stim = EPStimulator(Acquisition=acq, AOChannels=["ao0","ao1"], AONames=["cmd","stim"]);
    %   stim.pulseTrain("stim", Amplitude=5, Width=0.0005, Number=5, Frequency=20);
    %   stim.play([w0 w1], "my protocol");          % one column per AO channel
    %   DOLines adds clocked digital outputs (TTL), as extra 0/1 columns after the AOs.
    %
    %   Outputs run as a separate hardware task, so they never interrupt the
    %   recording. Each launch is written to the acquisition's event log.
    %
    %   Timing: the logged scan is software-timed (good to roughly one
    %   acquisition block). For sample-exact alignment set MarkerLine, e.g.
    %   "port0/line8": that digital line goes high for the length of every
    %   waveform. Wire it to one of the recorded DI lines and the onset can
    %   be read straight from the data (see findMarkerOnsets).

    properties
        % Board to use, by serial: "rig" = rigConfig().niSerial when started; "" = use Device
        DeviceSerial (1,1) string = "rig"
        Device (1,1) string = "Dev1"                    % NI-DAQmx name, looked up from DeviceSerial
        Rate (1,1) double {mustBePositive} = 10000
        AOChannels (1,:) string = "ao0"
        AONames (1,:) string = string.empty
        DOLines (1,:) string = string.empty % clocked digital outputs, after the AO columns (0/1)
        IdleValue (1,:) double = 0          % volts per AO channel held between waveforms (DO lines idle low)
        MarkerLine (1,1) string = ""        % "" = none
        Acquisition = []                    % EPAcquisition, for event logging
        Verbose (1,1) logical = true
    end

    properties (SetAccess = private)
        LaunchCount (1,1) double = 0
        SerialInUse (1,1) string = ""       % board serial resolved when the output task was built
    end

    properties (Access = private)
        Daq = []
        Config = ""
    end

    methods
        function obj = EPStimulator(opts)
            arguments
                opts.?EPStimulator
            end
            for f = string(fieldnames(opts))'
                obj.(f) = opts.(f);
            end
            if ~isempty(obj.Acquisition) && ~isfield(opts, "Rate")
                obj.Rate = obj.Acquisition.Rate;
            end
        end

        function prepare(obj)
            %PREPARE Build the output task now, so the first play starts without delay.
            obj.getDaq();
        end

        function tf = isBusy(obj)
            tf = ~isempty(obj.Daq) && isvalid(obj.Daq) && obj.Daq.Running;
        end

        function play(obj, waveform, label, details)
            %PLAY Output a waveform once, without blocking: nScans x (nAO + nDO),
            %   AO columns in volts, then DO columns as 0/1.
            arguments
                obj
                waveform double
                label (1,1) string = ""
                details struct = struct()
            end
            nAO = numel(obj.AOChannels) + numel(obj.DOLines);
            if isvector(waveform) && nAO == 1, waveform = waveform(:); end
            if size(waveform, 2) ~= nAO
                error("EPStimulator:size", "Waveform has %d columns; %d AO channels and %d DO lines configured.", size(waveform,2), numel(obj.AOChannels), numel(obj.DOLines));
            end
            nA = numel(obj.AOChannels);
            if any(any(abs(waveform(:, 1:nA)) > 10))
                error("EPStimulator:range", "Waveform exceeds +/-10 V.");
            end
            if obj.isBusy()
                error("EPStimulator:busy", "Previous waveform is still playing.");
            end
            d = obj.getDaq();
            idle = obj.idleAll();
            waveform(end, :) = idle;                        % always come back to idle
            if obj.MarkerLine ~= ""
                marker = ones(size(waveform, 1), 1);
                marker(end) = 0;
                waveform = [waveform marker];
            end
            preload(d, waveform);
            obj.LaunchCount = obj.LaunchCount + 1;
            start(d);       % log after start returns: closest software estimate of onset
            if ~isempty(obj.Acquisition)
                details.launch = obj.LaunchCount;
                details.nScans = size(waveform, 1);
                details.channels = obj.AOChannels;
                details.marker = obj.MarkerLine;
                obj.Acquisition.logEvent("stim", label, details);
            end
            obj.say("Launch %d (%s): %.3f s", obj.LaunchCount, label, size(waveform,1) / obj.Rate);
        end

        function w = pulseTrain(obj, channel, varargin)
            %PULSETRAIN Play a makePulseTrain waveform on one AO channel (others idle).
            %   stim.pulseTrain("stim", Amplitude=5, Width=0.001, Number=10, Frequency=50)
            k = obj.channelIndex(channel);
            p = makePulseTrain(obj.Rate, varargin{:});
            idle = obj.idleAll();
            w = repmat(idle, numel(p), 1);
            w(:, k) = p;
            details = struct(varargin{:});
            details.channel = channel;
            obj.play(w, "pulseTrain " + channel, details);
        end

        function wait(obj, timeout)
            %WAIT Block until the current waveform has finished.
            arguments
                obj
                timeout (1,1) double = 60
            end
            t = tic;
            while obj.isBusy() && toc(t) < timeout
                pause(0.01);
            end
        end

        function setIdle(obj)
            %SETIDLE Drive every AO channel to IdleValue now (and marker low).
            if obj.isBusy(), stop(obj.Daq); end
            d = obj.getDaq();
            v = obj.idleAll();
            if obj.MarkerLine ~= "", v = [v 0]; end
            write(d, v);
        end

        function delete(obj)
            if ~isempty(obj.Daq) && isvalid(obj.Daq)
                try, stop(obj.Daq); catch, end
                delete(obj.Daq);
            end
        end
    end

    methods (Access = private)
        function d = getDaq(obj)
            ser = obj.DeviceSerial;
            if ser == "rig", ser = rigConfig().niSerial; end
            if ser ~= "", obj.Device = findNIDevice(ser); end
            obj.SerialInUse = ser;
            cfg = strjoin([obj.Device, string(obj.Rate), obj.AOChannels, "do", obj.DOLines, obj.MarkerLine], "|");
            if ~isempty(obj.Daq) && isvalid(obj.Daq) && cfg == obj.Config
                d = obj.Daq; return
            end
            if ~isempty(obj.Daq) && isvalid(obj.Daq), delete(obj.Daq); end
            d = daq("ni");
            d.Rate = obj.Rate;
            for c = obj.AOChannels
                addoutput(d, obj.Device, c, "Voltage");
            end
            for l = obj.DOLines
                addoutput(d, obj.Device, l, "Digital");
            end
            if obj.MarkerLine ~= ""
                addoutput(d, obj.Device, obj.MarkerLine, "Digital");
            end
            obj.Daq = d;
            obj.Config = cfg;
        end

        function v = idle(obj)
            n = numel(obj.AOChannels);
            v = obj.IdleValue;
            if isscalar(v), v = repmat(v, 1, n); end
            if numel(v) ~= n, error("EPStimulator:idle", "IdleValue needs one value per AO channel."); end
        end

        function v = idleAll(obj)
            v = [obj.idle() zeros(1, numel(obj.DOLines))];
        end

        function k = channelIndex(obj, channel)
            k = find(obj.AONames == channel | obj.AOChannels == channel, 1);
            if isempty(k), error("EPStimulator:channel", "No AO channel named %s.", channel); end
        end

        function say(obj, varargin)
            if obj.Verbose, fprintf("[EPStimulator] " + varargin{1} + "\n", varargin{2:end}); end
        end
    end
end

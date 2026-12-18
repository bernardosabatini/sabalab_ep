function c = rigConfig(file)
%RIGCONFIG Hardware identity and wiring of this rig.
%
%   c = rigConfig()            % the active settings (config/rig.json), else the defaults below
%   c = rigConfig(file)        % the defaults overlaid with this settings JSON
%   c = rigConfig("defaults")  % the built-in defaults only
%
%   The Settings tab of EPRig edits these, loads and saves them as JSON, and
%   makes a file active by writing it to rigSettingsFile() (config/rig.json,
%   not tracked by git). Save one with saveRigConfig(c, file).
%
%   c.niSerial     serial of the NI board to use (hex, as NI MAX shows it)
%   c.ampSerial    MultiClamp 700B serial
%   c.dataDir      default save folder for EPRig
%   c.amp(k)       one entry per MultiClamp channel in use: which AI records its
%                  primary and secondary outputs (NaN = not recorded), which AO
%                  drives its external command ("" = none), and the command
%                  sensitivities set in Commander (V/V in VC, A/V in IC)
%   c.aiTerminal   terminal mode of AIs not read differentially, e.g.
%                  struct("ai3", "SingleEnded"). Each AIn pairs with AI(n+8) as
%                  its negative input; if that one is not connected the input
%                  picks up mains noise.
%   c.outputs      other outputs by name (stimulators, TTL lines): name, line,
%                  units ("V", "mA", ..., "TTL") and scale (units per volt)
%   c.markerLine   digital line held high during each protocol sweep ("" = none)
%   c.source       where the settings came from (a file, or "defaults")
arguments
    file (1,1) string = ""
end
c = defaults();
if file == "defaults", c = derived(c); return; end
if file == "", file = rigSettingsFile(); if ~isfile(file), c = derived(c); return; end; end
s = jsondecode(fileread(file));
for f = ["niSerial", "ampSerial", "dataDir"]
    if isfield(s, f), c.(f) = string(s.(f)); end
end
if isfield(s, "amp")
    a = s.amp; if ~iscell(a), a = num2cell(a); end
    c.amp = c.amp([]);
    for k = 1:numel(a)
        c.amp(k) = ampEntry(a{k});
    end
end
if isfield(s, "aiTerminal")
    t = s.aiTerminal;
    if isempty(t) || isempty(fieldnames(t)), c.aiTerminal = struct();
    else, c.aiTerminal = structfun(@string, t, UniformOutput=false); end
end
if isfield(s, "outputs")
    o = s.outputs; if ~iscell(o), o = num2cell(o); end
    c.outputs = c.outputs([]);
    for k = 1:numel(o)
        c.outputs(k) = struct("name", string(o{k}.name), "line", lower(string(o{k}.line)), ...
            "units", string(pickStr(o{k}, "units", "V")), "scale", pickNum(o{k}, "scale", 1));
    end
end
if isfield(s, "markerLine"), c.markerLine = string(pickStr(s, "markerLine", "")); end
c.source = string(file);
c = derived(c);
end

function c = defaults()
c.niSerial = "2A4ABE9";          % NI USB-6453 that the amplifier is wired to (was Dev1)
c.ampSerial = "00106611";        % MultiClamp 700B
c.dataDir = "C:\data\sabalab_ep";
c.amp(1) = struct("channel", 1, ...
    "aiPrimary", 0, ...          % AI0 <- primary output (verified 2026-12-11)
    "aiSecondary", 1, ...        % AI1 <- secondary output (verified 2026-12-11)
    "aoCommand", "ao0", ...      % AO0 -> external command
    "vcCmdSensitivity", 0.020, ...  % 20 mV/V, measured; not readable via SDK
    "icCmdSensitivity", 400e-12);   % 400 pA/V, from Commander's telegraph
c.amp(2) = struct("channel", 2, ...
    "aiPrimary", 2, ...          % AI2 <- primary output (verified 2026-12-14 by its gain)
    "aiSecondary", 3, ...        % AI3 <- secondary output (verified 2026-12-14; read single-ended, below)
    "aoCommand", "ao1", ...      % AO1 -> external command (verified 2026-12-14, measureCell)
    "vcCmdSensitivity", 0.020, ...
    "icCmdSensitivity", 400e-12);
% AI11 is unconnected (2026-12-14): AI3 differential 43 mV rms, single-ended 0.9 mV.
c.aiTerminal = struct("ai3", "SingleEnded");
% Outputs that are not amplifier commands (stimulators, shutters, TTL lines):
% name, line ("ao2", "port0/line1"), units ("V", "mA", ... or "TTL" for a
% digital line) and scale (units per volt; 1 for V).
c.outputs = struct("name", {}, "line", {}, "units", {}, "scale", {});
c.markerLine = "";               % digital line high during every protocol sweep ("" = none)
c.source = "defaults";
end

function e = ampEntry(s)
% One channel's wiring from JSON (null / missing -> not wired).
ao = "";
if isfield(s, "aoCommand") && ~isempty(s.aoCommand), ao = string(s.aoCommand); end
e = struct("channel", pickNum(s, "channel", NaN), "aiPrimary", pickNum(s, "aiPrimary", NaN), ...
    "aiSecondary", pickNum(s, "aiSecondary", NaN), "aoCommand", ao, ...
    "vcCmdSensitivity", pickNum(s, "vcCmdSensitivity", 0.020), ...
    "icCmdSensitivity", pickNum(s, "icCmdSensitivity", 400e-12));
end

function v = pickNum(s, f, d)
v = d;
if isfield(s, f) && ~isempty(s.(f)), v = double(s.(f)); end
end

function c = derived(c)
% single-channel names kept for existing callers (the first channel)
if isempty(c.amp)
    c.ampChannel = 1; c.aiCurrent = NaN; c.aiSecondary = NaN; c.aoCommand = ""; c.vcCmdSensitivity = 0.020;
    return
end
c.ampChannel = c.amp(1).channel;
c.aiCurrent = c.amp(1).aiPrimary;
c.aiSecondary = c.amp(1).aiSecondary;
c.aoCommand = c.amp(1).aoCommand;
c.vcCmdSensitivity = c.amp(1).vcCmdSensitivity;
end

function v = pickStr(s, f, d)
v = d;
if isfield(s, f) && ~isempty(s.(f)), v = string(s.(f)); end
end

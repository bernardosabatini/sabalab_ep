function file = saveRigConfig(c, file)
%SAVERIGCONFIG Write rig settings (as rigConfig returns them) to a JSON file.
%   saveRigConfig(c, "C:\rigs\twoChannel.json")
%   saveRigConfig(c)            % makes them active: rigSettingsFile()
%   Not-wired inputs (NaN) are written as null.
arguments
    c (1,1) struct
    file (1,1) string = rigSettingsFile()
end
s.format = "sabalab_ep rig settings";
s.formatVersion = 1;
s.saved = string(datetime("now", "Format", "yyyy-MM-dd HH:mm:ss"));
s.niSerial = c.niSerial;
s.ampSerial = c.ampSerial;
s.dataDir = c.dataDir;
s.amp = cell(1, numel(c.amp));
for k = 1:numel(c.amp)
    a = c.amp(k);
    e = struct("channel", a.channel, "aiPrimary", nul(a.aiPrimary), "aiSecondary", nul(a.aiSecondary), ...
        "aoCommand", nul(a.aoCommand), "vcCmdSensitivity", a.vcCmdSensitivity, "icCmdSensitivity", a.icCmdSensitivity);
    s.amp{k} = e;
end
s.outputs = {};
if isfield(c, "outputs"), s.outputs = num2cell(c.outputs); end
s.markerLine = "";
if isfield(c, "markerLine"), s.markerLine = c.markerLine; end
s.aiTerminal = c.aiTerminal;
if isempty(fieldnames(s.aiTerminal)), s.aiTerminal = struct(); end
folder = fileparts(file);
if folder ~= "" && ~isfolder(folder), mkdir(folder); end
fid = fopen(file, "w");
if fid < 0, error("saveRigConfig:open", "Cannot write %s", file); end
fprintf(fid, "%s\n", jsonencode(s, PrettyPrint=true));
fclose(fid);
end

function v = nul(v)
% NaN / "" -> [] so jsonencode writes null
if (isnumeric(v) && isnan(v)) || ((isstring(v) || ischar(v)) && strlength(v) == 0), v = []; end
end

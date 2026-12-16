function f = rigSettingsFile()
%RIGSETTINGSFILE The active rig settings: <repo>/config/rig.json (read by rigConfig).
%   Not tracked by git: each rig keeps its own. Absent = rigConfig's defaults.
f = fullfile(fileparts(fileparts(mfilename("fullpath"))), "config", "rig.json");
end

function testRigSettings(saveDir)
%TESTRIGSETTINGS Drive the Settings tab: show, check, save, load and apply rig settings.
%   Checks that the form shows the active settings (board by serial among the
%   connected boards), flags wiring errors (AI or AO used twice, a
%   differential input whose negative line is in use), saves and loads JSON,
%   and that Apply makes the settings active (rigConfig reads them) and
%   rebuilds the window: dropping channel 2 leaves one scope channel and two
%   recordable inputs; loading the two-channel file brings channel 2 back and
%   its scope works. Apply is refused while recording. The active settings
%   file is restored afterwards. MODEL CELL on channel 2 (a few test pulses).
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_settings_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
active = rigSettingsFile();
backup = "";
if isfile(active), backup = fullfile(saveDir, "active_backup.json"); copyfile(active, backup); end
restore = onCleanup(@() restoreActive(active, backup));

app = EPRig(SaveDir=saveDir, Visible=false);
cleanup = onCleanup(@() delete(app));
p = app.Settings;
u = p.controls();
c0 = rigConfig();
assert(string(u.board.Value) == c0.niSerial, "board shown by serial");
assert(any(contains(string(u.board.Items), "USB-6453")), "connected boards listed");
assert(isequal(rigConfig(), p.getConfig()) || isequaln(stripSource(rigConfig()), stripSource(p.getConfig())), ...
    "form shows the active settings");
assert(isempty(p.check()), "active settings are valid");
fprintf("board items: %s\n", strjoin(string(u.board.Items), " | "));

% wiring errors
r2 = u.rows(2); r1 = u.rows(1);
sec0 = r2.sec.Value;
r2.sec.Value = 10; r2.secTerm.Value = "Differential"; r2.sec.ValueChangedFcn(r2.sec, []);
errs = p.check(); disp(errs)
assert(any(contains(errs, "AI10 is the negative input of AI2")), "negative line of a differential input");
assert(u.apply.Enable == "off", "Apply blocked by errors");
r2.sec.Value = sec0; r2.secTerm.Value = "SingleEnded";
ao0 = r1.ao.Value; r1.ao.Value = "ao1"; r1.ao.ValueChangedFcn(r1.ao, []);
errs = p.check(); disp(errs)
assert(any(contains(errs, "AO1 drives more than one channel")), "AO used twice");
r1.ao.Value = ao0; r1.ao.ValueChangedFcn(r1.ao, []);
assert(isempty(p.check()), "valid again");

% save / load
two = fullfile(saveDir, "two_channels.json");
p.saveFile(two);
assert(isequaln(stripSource(rigConfig(two)), stripSource(p.getConfig())), "saved file reads back the same");

% apply: channel 1 only
r2.use.Value = false; r2.use.ValueChangedFcn(r2.use, []);
assert(p.Dirty, "edits mark the form unapplied");
assert(p.apply(), "applied");
c1 = rigConfig();
assert(isequal([c1.amp.channel], 1) && c1.source == active, "rigConfig reads the applied settings");
assert(isequal([app.Amplifiers.Channel], 1), "amplifiers reopened for channel 1 only");
ui = app.controls();
assert(numel(ui.scopeCh) == 1 && numel(ui.inputs) == 2, "scope and record tabs rebuilt");
ui.tabs.SelectedTab = ui.settingsTab;
exportapp(app.Figure, fullfile(saveDir, "rig_settings.png"));

% load the two-channel file and apply
p.loadFile(two);
assert(p.Dirty, "loaded settings are not active until applied");
assert(p.apply(), "applied two channels");
assert(isequal(sort([app.Amplifiers.Channel]), [1 2]), "channel 2 back");
ui = app.controls();
ui.scopeCh(1).Value = false;                  % channel 2 only (channel 1 may be noisy)
app.startScope(); waitFor(4);
r = app.Scope.Results;
fprintf("ch%d after apply: Rt %.0f MΩ, Rs %.1f MΩ, Cm %.1f pF\n", r.channel, r.Rt / 1e6, r.Rs / 1e6, r.Cm * 1e12);
assert(r.channel == 2 && r.Rt > 300e6 && r.Rt < 800e6, "scope works after apply");
app.stopScope();

% refused while recording
app.startRecording(); waitFor(1);
assert(~p.apply(), "Apply refused while recording");
assert(contains(p.controls().status.Text, "stop recording"), "says why");
app.stopRecording();
fprintf("PASS\n");
end

function c = stripSource(c)
c = rmfield(c, "source");
end

function restoreActive(active, backup)
if backup ~= "", copyfile(backup, active); elseif isfile(active), delete(active); end
end

function waitFor(s)
t = tic;
while toc(t) < s, pause(0.05); end
end

function testRigWindow(saveDir)
%TESTRIGWINDOW Drive the rig window: scope on every channel, then a recording.
%   Scope: test pulses on all amplifier channels at once; a channel whose
%   transient fits must read as the MCB-1 model cell (~10 MΩ / 500 MΩ / 36 pF),
%   and changing the VC step in the window must reach the pulses.
%   Record: starting a recording stops the scope; a note and a new file are
%   logged at their scans; the chart shows every input in its units; the files
%   record each input's terminal mode. Saves screenshots of both tabs to saveDir.
%   MODEL CELLS only: drives the command AOs. Amplifier settings are not changed.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_rig_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
app = EPRig(SaveDir=saveDir, Visible=false);
cleanup = onCleanup(@() delete(app));
wait = @(s) waitFor(s);

% scope
app.startScope(); wait(4);
assert(app.Scope.IsRunning && isempty(app.Scope.LastError), "scope runs without errors");
fitted = 0;
for r = app.Scope.Results
    fprintf("ch%d %s step %g mV n=%d: Rt %.1f MΩ, Rs %.2f MΩ, Rm %.1f MΩ, Cm %.2f pF, fit %d\n", r.channel, r.mode, ...
        r.step * 1e3, r.nAveraged, r.Rt / 1e6, r.Rs / 1e6, r.Rm / 1e6, r.Cm * 1e12, r.fitOK);
    if r.mode == "VC" && r.fitOK
        fitted = fitted + 1;
        assert(r.Rs > 5e6 && r.Rs < 20e6 && r.Rm > 400e6 && r.Rm < 600e6 && r.Cm > 25e-12 && r.Cm < 50e-12, ...
            "channel %d reads as the model cell", r.channel);
    else
        warning("testRigWindow:nofit", "Channel %d: no cell transient fitted (noise, mode or not a model cell).", r.channel);
    end
end
assert(fitted >= 1, "at least one channel reads a cell");
u = app.controls();
u.vcStep.Value = 10; u.vcStep.ValueChangedFcn(u.vcStep, []);
wait(2);
assert(all(abs([app.Scope.Results([app.Scope.Results.mode] == "VC").step] - 0.010) < 1e-6), "VC step change reaches the pulses");
u = app.controls();
assert(contains(u.scope(1).read.Text, "Rt"), "readout shown");
exportapp(app.Figure, fullfile(saveDir, "rig_scope.png"));

% record
app.startRecording();
assert(~app.Scope.IsRunning && app.Acq.IsRunning, "recording stops the scope");
wait(3);
app.addNote("test note");
wait(1.5);
u.newFile.ButtonPushedFcn([], []);
wait(2.5);
u.tabs.SelectedTab = u.recordTab;
exportapp(app.Figure, fullfile(saveDir, "rig_record.png"));
nIn = numel(app.Acq.AIChannels);
assert(numel(app.Chart.Lines) == nIn && all(arrayfun(@(l) numel(l.XData), app.Chart.Lines) > 100), "chart shows every input");
assert(all(app.Chart.Units ~= "V"), "inputs shown in amplifier units");
app.stopRecording();
ev = readEPEvents(fullfile(saveDir, app.Acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan", "type", "label"]));
assert(any(ev.type == "note" & ev.label == "test note") && any(ev.type == "newfile"), "note and new file logged");
f = dir(fullfile(saveDir, "*.bin"));
assert(numel(f) == 2, "two files");
d = readEPData(fullfile(saveDir, f(1).name));
want = aiTerminalConfig(app.Acq.AIChannels); want(want == "") = "Differential";
assert(isequal(string({d.meta.channels(1:nIn).terminal}), want), "terminal modes recorded");
fprintf("PASS\n");
end

function waitFor(s)
t = tic;
while toc(t) < s, pause(0.05); end
end

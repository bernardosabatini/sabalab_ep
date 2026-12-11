function testAmplifierScaling(saveDir)
%TESTAMPLIFIERSCALING Record primary (AI0) and secondary (AI1) with the MultiClamp
%   attached and change gain and filter settings mid-run, two ways:
%     - through the recording's own amplifier object (as MultiClampPanel does),
%       which must be logged at once with source "interface";
%     - through a second, independent connection, standing in for a user
%       turning a knob in MultiClamp Commander, which must be found by polling
%       with source "commander".
%   Each change must start a new file with the new scale/filter and the scaled
%   signals must stay continuous. MODEL CELL only: holding is enabled at
%   -20 mV during the run; settings are restored afterwards.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_amp_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
c = rigConfig();
mc = MultiClamp700B(Channel=1);
commander = MultiClamp700B(Channel=1);     % separate SDK handle: its changes are "external"
mc.setMode("VC");
s0 = mc.getAll();
cleanup = onCleanup(@() mc.restore(s0));
mc.setPrimarySignal("Im");   mc.set("PrimarySignalGain", 1); mc.set("PrimarySignalLPF", 10000);
mc.setSecondarySignal("Vm"); mc.set("SecondarySignalGain", 1);
mc.set("Holding", -0.020); mc.set("HoldingEnable", true);
pause(0.5);

acq = EPAcquisition(SaveDir=saveDir, AIChannels=[c.amp(1).aiPrimary c.amp(1).aiSecondary], ...
    AINames=["primary", "secondary"], Amplifier=mc, Verbose=true);
acq.start();
pause(1.5); mc.set("PrimarySignalGain", 2);                 % interface
pause(1.5); commander.set("SecondarySignalGain", 5);        % "Commander"
pause(1.5); commander.set("PrimarySignalLPF", 2000);        % "Commander": filter only
pause(1.0); commander.set("PipetteOffset", commander.get("PipetteOffset") + 1e-4);  % not a recording setting
pause(1.5);
acq.stop();
delete(commander);

files = dir(fullfile(saveDir, "*.bin"));
fprintf("%d files\n", numel(files));
assert(numel(files) == 4, "expected 4 files, got %d", numel(files));
expect = [2000 100 10000; 1000 100 10000; 1000 20 10000; 1000 20 2000];   % pA/V, mV/V, LPF per file
mP = zeros(1, 4); mS = zeros(1, 4);
for k = 1:4
    d = readEPData(fullfile(files(k).folder, files(k).name));
    ch = d.meta.channels;
    mP(k) = median(d.primary(min(end, 2001):end));
    mS(k) = median(d.secondary(min(end, 2001):end));
    lpf = d.meta.amplifier.PrimarySignalLPF;
    fprintf("%s: %s %g %s/V median %.1f | %s %g %s/V median %.2f | LPF %g | %s\n", files(k).name, ...
        ch(1).signal, ch(1).scale, ch(1).units, mP(k), ch(2).signal, ch(2).scale, ch(2).units, mS(k), lpf, d.meta.note);
    assert(ch(1).units == "pA" && abs(ch(1).scale - expect(k,1)) < 1e-6, "file %d primary scale", k);
    assert(ch(2).units == "mV" && abs(ch(2).scale - expect(k,2)) < 1e-6, "file %d secondary scale", k);
    assert(lpf == expect(k,3), "file %d LPF %g", k, lpf);
    assert(ch(1).amplifierChannel == 1 && ch(2).amplifierChannel == 1);
end
assert(max(mP) - min(mP) < 10, "scaled current should not depend on gain (%s pA)", mat2str(mP, 3));
% the absolute level carries the AI1 input offset (it drifted by ~5 mV of Vm on 2026-12-11), so
% check that the secondary is independent of its gain and roughly at holding
assert(max(mS) - min(mS) < 1, "scaled secondary should not depend on gain (%s mV)", mat2str(mS, 3));
assert(all(abs(mS - (-20)) < 5), "secondary should read about -20 mV (%s)", mat2str(mS, 3));

ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan", "type", "label"]));
amp = ev(ev.type == "amplifier", :);
assert(height(amp) == 4, "expected 4 amplifier events, got %d", height(amp));
src = arrayfun(@(k) string(amp.details{k}.source), 1:height(amp));
assert(isequal(src, ["interface" "commander" "commander" "commander"]), "sources %s", strjoin(src));
assert(contains(amp.label(4), "PipetteOffset"), "pipette offset change logged");
% each new file starts exactly at its amplifier event's scan
nf = ev(ev.type == "newfile", :);
assert(isequal(nf.scan(:), amp.scan(1:3)), "new files start at the change scans");
% the interface change is logged within ~50 ms of when it was made (not at a poll)
t = amp.scan(1) / acq.Rate;
fprintf("interface change logged at %.3f s\n", t);
assert(abs(t - 1.5) < 0.3, "interface change time %.3f s", t);
fprintf("PASS\n");
end

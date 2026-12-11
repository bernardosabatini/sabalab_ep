function testAmplifierScaling(saveDir)
%TESTAMPLIFIERSCALING Record primary (AI0) and secondary (AI1) with the MultiClamp
%   attached; change gains mid-run and check that a new file starts with the new
%   scales and the scaled signals are continuous. MODEL CELL only: holding is
%   enabled at -20 mV during the run; settings are restored afterwards.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_amp_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
c = rigConfig();
mc = MultiClamp700B();
mc.setMode("VC");
s0 = mc.getAll();
cleanup = onCleanup(@() mc.restore(s0));
mc.setPrimarySignal("Im");   mc.set("PrimarySignalGain", 1);
mc.setSecondarySignal("Vm"); mc.set("SecondarySignalGain", 1);
mc.set("Holding", -0.020); mc.set("HoldingEnable", true);
pause(0.5);

acq = EPAcquisition(SaveDir=saveDir, AIChannels=[c.aiCurrent c.aiSecondary], ...
    AINames=["primary", "secondary"], Amplifier=mc, Verbose=true);
acq.start();
pause(1.5); mc.set("PrimarySignalGain", 2);
pause(2.0); mc.set("SecondarySignalGain", 5);
pause(2.0);
acq.stop();

files = dir(fullfile(saveDir, "*.bin"));
fprintf("%d files\n", numel(files));
assert(numel(files) == 3, "expected 3 files, got %d", numel(files));
expect = [2000 100; 1000 100; 1000 20];   % [pA/V primary, mV/V secondary] per file
mP = zeros(1, 3); mS = zeros(1, 3);
for k = 1:3
    d = readEPData(fullfile(files(k).folder, files(k).name));
    ch = d.meta.channels;
    % skip the first 0.2 s: up to one poll interval straddles each change
    mP(k) = median(d.primary(min(end, 2001):end));
    mS(k) = median(d.secondary(min(end, 2001):end));
    fprintf("%s: primary %s %g %s/V median %.1f | secondary %s %g %s/V median %.2f\n", files(k).name, ...
        ch(1).signal, ch(1).scale, ch(1).units, mP(k), ch(2).signal, ch(2).scale, ch(2).units, mS(k));
    assert(ch(1).units == "pA" && abs(ch(1).scale - expect(k,1)) < 1e-6, "file %d primary scale", k);
    assert(ch(2).units == "mV" && abs(ch(2).scale - expect(k,2)) < 1e-6, "file %d secondary scale", k);
end
assert(max(mP) - min(mP) < 10, "scaled current should not depend on gain (%s pA)", mat2str(mP, 3));
assert(all(abs(mS - (-20)) < 2), "secondary should read about -20 mV (%s)", mat2str(mS, 3));
ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan", "type", "label"]));
assert(sum(ev.type == "amplifier") == 2);
fprintf("PASS\n");
end

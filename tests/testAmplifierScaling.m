function testAmplifierScaling(saveDir)
%TESTAMPLIFIERSCALING Record with the MultiClamp attached, change its gain mid-run,
%   and check that a new file starts with the new scale and the scaled current
%   is continuous. MODEL CELL only: holding is enabled at -20 mV during the run.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_amp_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mc = MultiClamp700B();
mc.setMode("VC");
s0 = mc.getAll();
cleanup = onCleanup(@() mc.restore(s0));
mc.setPrimarySignal("Im");
mc.set("PrimarySignalGain", 1);
mc.set("Holding", -0.020); mc.set("HoldingEnable", true);
pause(0.5);

acq = EPAcquisition(SaveDir=saveDir, AIChannels=0, AINames="Im", Amplifier=mc, Verbose=true);
acq.start();
pause(1.5); mc.set("PrimarySignalGain", 2);
pause(2.0); mc.set("PrimarySignalGain", 1);
pause(2.0);
acq.stop();

files = dir(fullfile(saveDir, "*.bin"));
fprintf("%d files\n", numel(files));
assert(numel(files) == 3, "expected 3 files (gain 1, 2, 1), got %d", numel(files));
expectScale = [2000 1000 2000];   % pA per volt at Rf 500 MOhm, gain 1/2/1
m = zeros(1, 3);
for k = 1:3
    d = readEPData(fullfile(files(k).folder, files(k).name));
    ch = d.meta.channels(1);
    % skip the first 0.2 s of files 2-3: up to one poll interval straddles the change
    x = d.Im(min(end, 2001):end);
    m(k) = median(x);
    fprintf("%s: scale %g %s/V, median %.1f pA, %d scans from scan %d\n", files(k).name, ch.scale, ch.units, m(k), numel(d.Im), d.scan(1));
    assert(ch.units == "pA" && abs(ch.scale - expectScale(k)) < 1e-6, "file %d scale", k);
end
assert(max(m) - min(m) < 10, "scaled current should not depend on gain (medians %s pA)", mat2str(m, 3));
ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan", "type", "label"]));
assert(sum(ev.type == "amplifier") == 2);
fprintf("PASS\n");
end

function testAcquisitionHardware(saveDir, device)
%TESTACQUISITIONHARDWARE Record 3 AI + 3 DI for ~4 s with a mid-run file
%   rollover, then check that no scans were lost or duplicated. Inputs only.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_test")
    device (1,1) string = ""     % "" = the rig board from rigConfig (by serial)
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if device == "", device = findNIDevice(rigConfig().niSerial); end
if isfolder(saveDir), rmdir(saveDir, "s"); end

acq = EPAcquisition(SaveDir=saveDir, Device=device, Rate=10000, ...
    AIChannels=0:2, AINames=["Im","Vm","aux"], DILines="port0/line0:2");
acq.DataAvailableFcn = @(x, first, a) assert(size(x,2) == 6);   % exercise the hook
t0 = tic;
acq.start();
pause(2); acq.newFile("after 2 s");
pause(2);
acq.logEvent("note", "end of test");
acq.stop();
elapsed = toc(t0);

files = dir(fullfile(saveDir, "*.bin"));
assert(numel(files) == 2, "expected 2 files, got %d", numel(files));
total = 0; nextScan = 0;
for k = 1:numel(files)
    d = readEPData(fullfile(files(k).folder, files(k).name));
    assert(d.meta.complete, "file %d not marked complete", k);
    assert(d.meta.nScans == size(d.data,1), "file %d: nScans mismatch", k);
    assert(d.scan(1) == nextScan, "file %d starts at scan %d, expected %d", k, d.scan(1), nextScan);
    assert(numel(d.names) == 6 && isequal(d.names(1:3), ["Im","Vm","aux"]), "channel names");
    nextScan = d.scan(end) + 1;
    total = total + size(d.data,1);
    fprintf("%s: %d scans, first %d, AI means %s, DI unique %s\n", files(k).name, ...
        size(d.data,1), d.scan(1), mat2str(mean(d.data(:,1:3)),3), mat2str(unique(d.data(:,4:6))'));
end
assert(total == acq.ScansAcquired);
fprintf("Total %d scans = %.3f s of data in %.2f s wall time (start/stop overhead included)\n", ...
    total, total/10000, elapsed);
ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan","type","label"]));
fprintf("PASS\n");
end

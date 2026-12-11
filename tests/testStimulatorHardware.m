function testStimulatorHardware(saveDir, device)
%TESTSTIMULATORHARDWARE Launch outputs while recording and check the recording
%   is uninterrupted and the launches are logged.
%   SAFE BY DESIGN: every AO sample is 0 V and the marker line is held low,
%   so nothing connected to the board is driven. It verifies that the output
%   task (AO + clocked DO marker) runs alongside acquisition.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_test")
    device (1,1) string = ""     % "" = the rig board from rigConfig (by serial)
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if device == "", device = findNIDevice(rigConfig().niSerial); end
if isfolder(saveDir), rmdir(saveDir, "s"); end

% waveform shape check (no hardware)
w = makePulseTrain(10000, Amplitude=5, Width=0.001, Number=3, Frequency=100, Delay=0.002, Post=0.002);
assert(w(1) == 0 && w(end) == 0 && sum(w == 5) == 30, "makePulseTrain shape");
on = find(diff(w) > 0) + 1;
assert(isequal(diff(on)', [100 100]), "makePulseTrain spacing");

acq = EPAcquisition(SaveDir=saveDir, Device=device, Rate=10000, ...
    AIChannels=0:2, AINames=["Im","Vm","aux"], DILines="port0/line0:2", Verbose=false);
stim = EPStimulator(Acquisition=acq, Device=device, AOChannels="ao0", AONames="cmd");
acq.start();
pause(0.5);
for k = 1:3
    stim.pulseTrain("cmd", Amplitude=0, Width=0.01, Number=5, Frequency=20);   % 0 V
    stim.wait();
    pause(0.3);
end

% raw check that a clocked DO marker line can share the AO task (held low)
delete(stim);   % release the AO subsystem
o = daq("ni"); o.Rate = 10000;
addoutput(o, device, "ao0", "Voltage");
addoutput(o, device, "port0/line8", "Digital");
preload(o, zeros(2000, 2)); start(o);
while o.Running, pause(0.01); end
fprintf("AO+DO task output %d scans\n", o.NumScansOutputByHardware);
delete(o);

pause(0.3);
acq.stop();

d = readEPData(fullfile(saveDir, acq.SessionName + "_001.bin"));
expected = acq.ScansAcquired;
assert(size(d.data,1) == expected);
ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
disp(ev(:, ["scan","type","label"]));
assert(sum(ev.type == "stim") == 3);
fprintf("Recorded %d scans (%.2f s) continuously with 3 launches. PASS\n", expected, expected/1e4);
end

function testMultiClampChannels()
%TESTMULTICLAMPCHANNELS Both MultiClamp channels controlled from one MATLAB session.
%   The SDK keeps one selected channel per process; this checks that two
%   MultiClamp700B objects still act on their own channels. Changes only the
%   output GAINS (what goes to the BNCs, not the headstage), so it is safe with
%   anything on either headstage; settings are restored afterwards. Needs
%   Commander showing both channels; channel 1's primary must be on AI0.
%   Also records with both channels and checks that a change made to channel 2
%   outside this program is found (through Commander's telegraph) and logged.
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
c = rigConfig();
m1 = MultiClamp700B(Channel=1); m2 = MultiClamp700B(Channel=2);
g1 = m1.get("PrimarySignalGain"); g2 = m2.get("PrimarySignalGain");
cleanup = onCleanup(@() restoreGains(m1, m2, g1, g2));
m1.set("PrimarySignalGain", 1); m2.set("PrimarySignalGain", 1);
d = daq("ni"); d.Rate = 10000; addinput(d, findNIDevice(c.niSerial), c.amp(1).aiPrimary, "Voltage");
noise = @() std(read(d, 3000, "OutputFormat", "Matrix"));
pause(0.5); n0 = noise();
m2.set("PrimarySignalGain", 5); m1.set("PrimarySignalGain", 2);
assert(m1.get("PrimarySignalGain") == 2 && m2.get("PrimarySignalGain") == 5, "each object keeps its own channel");
pause(0.8); n1 = noise();
m2.set("PrimarySignalGain", 1); pause(0.8); n2 = noise();
fprintf("ch1 primary noise on AI%d: %.4f V, ch1 gain 2: %.4f V, after ch2 change: %.4f V\n", ...
    c.amp(1).aiPrimary, n0, n1, n2);
assert(n1 / n0 > 1.6 && n1 / n0 < 2.5, "channel 1 gain 2 doubles AI0 noise");
assert(abs(n2 / n1 - 1) < 0.25, "changing channel 2 does not touch channel 1");
assert(m1.get("PrimarySignalGain") == 2, "channel 1 gain unchanged by channel 2");

% recording with both channels: a change to channel 2 made elsewhere (standing in for
% Commander) is found through its telegraph and logged against channel 2
saveDir = fullfile(tempdir, "sabalab_ep_channels_test");
if isfolder(saveDir), rmdir(saveDir, "s"); end
delete(d);
m1.set("PrimarySignalGain", 1);
other = MultiClamp700B(Channel=2);
acq = EPAcquisition(SaveDir=saveDir, AIChannels=[c.amp(1).aiPrimary c.amp(1).aiSecondary], ...
    AINames=["primary", "secondary"], Amplifier=[m1 m2], Verbose=true);
acq.start(); pause(1.5);
m1.get("PrimarySignalGain");                   % ch1 is the SDK's selected channel again
other.set("PrimarySignalGain", 2); pause(1.5);
acq.stop(); delete(other);
ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
amp = ev(ev.type == "amplifier", :);
disp(amp(:, ["scan", "label"]));
assert(height(amp) == 1 && amp.details{1}.channel == 2 && amp.details{1}.source == "commander" ...
    && contains(amp.label, "PrimarySignalGain 1 -> 2"), "channel 2 change logged once, as channel 2");
files = dir(fullfile(saveDir, "*.bin"));
assert(numel(files) == 2, "channel 2 gain change starts a new file");
dd = readEPData(fullfile(files(1).folder, files(1).name));
ma = dd.meta.amplifiers;                       % struct array, or cell if the channels differ in fields
if ~iscell(ma), ma = num2cell(ma); end
assert(numel(ma) == 2 && ma{2}.channel == 2, "both channels in metadata");
fprintf("ch1 ext. command sensitivity from telegraph: %g\n", ma{1}.extCmdSensitivity);
v1 = m1.getMeter(1); v2 = m2.getMeter(1);
fprintf("meters: ch1 %.2f mV, ch2 %.2f mV\n", v1 * 1e3, v2 * 1e3);
fprintf("PASS\n");
end

function restoreGains(m1, m2, g1, g2)
m1.set("PrimarySignalGain", g1); m2.set("PrimarySignalGain", g2);
end

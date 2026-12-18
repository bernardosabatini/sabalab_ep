function testMultiClampChannels()
%TESTMULTICLAMPCHANNELS Both MultiClamp channels controlled from one MATLAB session.
%   The SDK keeps one selected channel per process; this checks that two
%   MultiClamp700B objects still act on their own channels. Changes only the
%   output GAINS (what goes to the BNCs, not the headstage), so it is safe with
%   anything on either headstage; settings are restored afterwards. Needs
%   Commander showing both channels and the wiring in rigConfig (each channel's
%   primary and secondary output AIs, checked here through their gains).
%   Also records both channels and checks that a change made to channel 2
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
if n0 < 0.5e-3
    % the amplifier's noise is below the board's own (~0.1 mV): a gain change cannot show in it
    fprintf("  AI%d noise is at the board's floor: gain-on-noise check skipped (gain read back instead)\n", c.amp(1).aiPrimary);
else
    assert(n1 / n0 > 1.6 && n1 / n0 < 2.5, "channel 1 gain 2 doubles AI0 noise");
    assert(abs(n2 / n1 - 1) < 0.25, "changing channel 2 does not touch channel 1");
end
assert(m1.get("PrimarySignalGain") == 2, "channel 1 gain unchanged by channel 2");
delete(d);
m1.set("PrimarySignalGain", 1);

% channel 2's wiring: its primary gain scales the noise on its primary AI; its secondary,
% switched to 100xVm, moves its secondary AI by ~100x when the secondary gain goes 1 -> 100
s2 = m2.getAll();
cleanup2 = onCleanup(@() m2.restore(s2));
ai2 = [c.amp(2).aiPrimary c.amp(2).aiSecondary];
d = daq("ni"); d.Rate = 10000; addinput(d, findNIDevice(c.niSerial), ai2, "Voltage");
rd = @() read(d, 5000, "OutputFormat", "Matrix");
m2.setSecondarySignal("100xVm"); m2.set("SecondarySignalGain", 1); pause(0.8); x0 = rd();
m2.set("PrimarySignalGain", 20); m2.set("SecondarySignalGain", 100); pause(0.8); x1 = rd();
m2.restore(s2); delete(d);
fprintf("ch2 primary AI%d noise %.2f -> %.2f mV (gain x20); secondary AI%d mean %.1f -> %.1f mV (gain x100)\n", ...
    ai2(1), std(x0(:,1))*1e3, std(x1(:,1))*1e3, ai2(2), mean(x0(:,2))*1e3, mean(x1(:,2))*1e3);
assert(std(x1(:,1)) / std(x0(:,1)) > 5, "channel 2 primary is on AI%d", ai2(1));
assert(abs(mean(x1(:,2)) - mean(x0(:,2))) > 0.05, "channel 2 secondary is on AI%d", ai2(2));

% recording with both channels: a change to channel 2 made elsewhere (standing in for
% Commander) is found through its telegraph and logged against channel 2
saveDir = fullfile(tempdir, "sabalab_ep_channels_test");
if isfolder(saveDir), rmdir(saveDir, "s"); end
other = MultiClamp700B(Channel=2);
ais = [c.amp(1).aiPrimary c.amp(1).aiSecondary ai2];
acq = EPAcquisition(SaveDir=saveDir, AIChannels=ais, ...
    AINames=["ch1_primary", "ch1_secondary", "ch2_primary", "ch2_secondary"], Amplifier=[m1 m2], Verbose=true);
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
fprintf("ext. command sensitivity from telegraph: ch1 %g, ch2 %g\n", ma{1}.extCmdSensitivity, ma{2}.extCmdSensitivity);
ch = dd.meta.channels;
for k = 1:4
    fprintf("  %-14s amp ch%d %-14s %g %s/V\n", ch(k).name, ch(k).amplifierChannel, ch(k).signal, ch(k).scale, ch(k).units);
end
assert(isequal([ch(1:4).amplifierChannel], [1 1 2 2]), "AIs mapped to amplifier channels");
tcWant = aiTerminalConfig(ais); tcWant(tcWant == "") = "Differential";
assert(isequal(string({ch(1:4).terminal}), tcWant), "terminal configuration from rigConfig");
vRaw = readEPData(fullfile(files(1).folder, files(1).name), [], Scaled=false);
fprintf("  terminals %s; raw noise (mV rms) %s\n", strjoin(tcWant, "/"), mat2str(std(vRaw.data(:, 1:4))*1e3, 3));
assert(all(std(vRaw.data(:, [2 4])) < 0.005), "secondary outputs quiet (AI3 needs single-ended while AI11 is open)");
want = ["primary " + m2.getPrimarySignal(), "secondary " + m2.getSecondarySignal()];
assert(isequal([string(ch(3).signal) string(ch(4).signal)], want), "channel 2 signals labelled");
d2 = readEPData(fullfile(files(2).folder, files(2).name));
assert(d2.meta.channels(3).scale * 2 == ch(3).scale, "file 2 has channel 2's new primary scale");
v1 = m1.getMeter(1); v2 = m2.getMeter(1);
fprintf("meters: ch1 %.2f mV, ch2 %.2f mV\n", v1 * 1e3, v2 * 1e3);
fprintf("PASS\n");
end

function restoreGains(m1, m2, g1, g2)
m1.set("PrimarySignalGain", g1); m2.set("PrimarySignalGain", g2);
end

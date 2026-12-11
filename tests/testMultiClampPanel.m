function testMultiClampPanel(saveDir)
%TESTMULTICLAMPPANEL Drive the MultiClamp control window while recording.
%   Builds the panel (hidden) for channel 1, changes settings through its
%   controls exactly as a click would, and checks that the amplifier took the
%   change, that the recording logged it as an "interface" change at once and
%   started a new file where needed, and that a change made outside the panel
%   (standing in for Commander) shows up in the panel. Saves a screenshot to
%   saveDir. MODEL CELL only: changes holding, gain, filter and mode;
%   everything is restored afterwards.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_panel_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
c = rigConfig();
mc = MultiClamp700B(Channel=1);
other = MultiClamp700B(Channel=1);             % stands in for Commander
mc.setMode("VC");
s0 = mc.getAll();
cleanup = onCleanup(@() mc.restore(s0));
mc.set("PrimarySignalGain", 1); mc.set("PrimarySignalLPF", 10000); mc.setPrimarySignal("Im");
mc.set("Holding", 0); mc.set("HoldingEnable", false);

p = MultiClampPanel(mc, Visible=false);
pc = onCleanup(@() delete(p));
acq = EPAcquisition(SaveDir=saveDir, AIChannels=[c.amp(1).aiPrimary c.amp(1).aiSecondary], ...
    AINames=["primary", "secondary"], Amplifier=mc, Verbose=true);
acq.start();
ctl = p.controls(1);

pass = 0;
    function check(ok, what)
        if ok, pass = pass + 1; fprintf("  ok   %s\n", what);
        else, error("testMultiClampPanel:fail", "FAILED: %s", what); end
    end
    function setCtl(h, v)
        h.Value = v; h.ValueChangedFcn(h, []);
    end

pause(1);
check(ctl.dd.PrimarySignalGain.Value == 1 && ctl.dd.PrimarySignal.Value == 0, "panel shows gain 1, Im");
setCtl(ctl.dd.PrimarySignalGain, 5);
check(mc.get("PrimarySignalGain") == 5, "gain dropdown sets gain 5");
pause(1);
setCtl(ctl.dd.PrimarySignalLPF, 2000);
check(mc.get("PrimarySignalLPF") == 2000, "low-pass dropdown sets 2 kHz");
pause(0.5);
setCtl(ctl.num.Holding, -20);                  % mV
check(abs(mc.get("Holding") + 0.020) < 1e-4, "holding field (mV) sets -20 mV");
setCtl(ctl.bool.HoldingEnable, true);
check(mc.get("HoldingEnable"), "holding enable checkbox");
pause(2);                                      % meters settle in ~0.5 s, refresh every 0.5 s
im = sscanf(ctl.im.Text, "%f");
fprintf("  meters: %s / %s\n", ctl.vm.Text, ctl.im.Text);
check(im < -25 && im > -55, "Im meter about -40 pA on the model cell at -20 mV");

% a change made elsewhere appears in the panel on the next refresh
other.set("PrimarySignalGain", 2);
pause(1.2);
ctl = p.controls(1);
check(ctl.dd.PrimarySignalGain.Value == 2, "external gain change shows in panel");

% mode switch: IC panel and pA units
setCtl(ctl.modeBtn.IC, true);
ctl = p.controls(1);
check(mc.getMode() == "IC" && ctl.icPanel.Visible == "on" && ctl.vcPanel.Visible == "off", "IC button switches mode and panels");
check(ctl.unitLbl.Holding.Text == "pA", "holding shown in pA in IC");
check(any(ctl.dd.SecondarySignal.Items == "Icmd"), "IC signal list");
setCtl(ctl.modeBtn.VC, true);
ctl = p.controls(1);
check(mc.getMode() == "VC" && ctl.unitLbl.Holding.Text == "mV", "back to VC");
pause(0.5);
exportapp(p.Figure, fullfile(saveDir, "panel.png"));
acq.stop();
delete(other);

ev = readEPEvents(fullfile(saveDir, acq.SessionName + "_events.jsonl"));
amp = ev(ev.type == "amplifier", :);
disp(amp(:, ["scan", "label"]));
src = arrayfun(@(k) string(amp.details{k}.source), 1:height(amp));
check(sum(src == "commander") == 1 && contains(amp.label(src == "commander"), "PrimarySignalGain 5 -> 2"), ...
    "external change logged once as commander");
check(all(src(src ~= "commander") == "interface") && sum(src == "interface") >= 5, "panel changes logged as interface");
files = dir(fullfile(saveDir, "*.bin"));
nf = ev.scan(ev.type == "newfile");
check(numel(files) == 1 + numel(unique(nf(nf > 0))), "one file per recording-settings change");
check(amp.scan(1) > 5000, "first change stamped after start (not at scan 0)");
d = readEPData(fullfile(files(2).folder, files(2).name));
check(abs(d.meta.channels(1).scale - 400) < 1e-9 && d.meta.amplifier.PrimarySignalGain == 5, "file 2 is at gain 5 (400 pA/V)");
fprintf("%d checks passed, %d files. Screenshot: %s\nPASS\n", pass, numel(files), fullfile(saveDir, "panel.png"));
end

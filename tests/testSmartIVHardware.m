function testSmartIVHardware(channel, saveDir)
%TESTSMARTIVHARDWARE Smart IV through EPRig on a model cell (MCB-1, no spikes).
%   Switches the channel to current clamp for the test and restores its mode.
%   A model cell rests at 0 mV, so the health check is off; it has no
%   spikes, so the run ends when Vm passes -10 mV. Checks:
%     - the probe's Rin (about 500 MOhm) and the planned step (10 mV -> 20 pA);
%     - the first sweep reaches about -110 mV and the steps are ~10 mV apart;
%     - sweeps are aligned on the command readout and deliver their current;
%     - the RC check pauses during the run and resumes after it;
%     - start / sweep / end events, the JSON summary and the PNG are written.
arguments
    channel (1,1) double = 2
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_iv")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
app = EPRig(SaveDir=saveDir, Visible=false);
amp = app.Amplifiers([app.Amplifiers.Channel] == channel);
mode0 = amp.getMode();
fprintf("Channel %d was in %s\n", channel, mode0);
cleanup = onCleanup(@() restoreAndClose(app, amp, mode0));   % the mode first, then close the amplifiers
if mode0 ~= "IC", amp.setMode("IC"); pause(1); end
u = app.controls();

u.rcPeriod.Value = 3;
u.rcOn.Value = true;
app.startRecording();
t = tic; while app.Acq.ScansAcquired == 0 && toc(t) < 15, pause(0.1); end
pause(5);
app.runSmartIV(channel, 10, CheckHealth=false, Interval=2);
iv = app.Smart;
assert(app.RC.Suspended, "RC check paused during the IV");
t = tic;
while iv.isRunning() && toc(t) < 120, pause(0.2); end
fprintf("%s\nStopped: %s\n", iv.Message, iv.StopReason);
if ~isempty(iv.LastError), fprintf("%s\n", getReport(iv.LastError, "extended")); end
assert(~iv.isRunning(), "IV finished");
pause(4);
assert(~app.RC.Suspended && app.RC.IsRunning, "RC check resumed");
app.stopRecording();

c = iv.Cell; sw = iv.Sweeps;
fprintf("Cell: Vrest %.1f mV, Rin %.0f MOhm, tau %.1f ms (%s); step %g pA, first %g pA\n", ...
    c.Vrest, c.Rin, c.tau, c.source, iv.DeltaPA, iv.FirstPA);
[~, o] = sort([sw.I]); sw = sw(o);
fprintf("  I:     %s\n  Imeas: %s\n  Vss:   %s\n", mat2str([sw.I]), mat2str(round([sw.Imeas], 1)), mat2str(round([sw.Vss], 1)));
assert(contains(iv.StopReason, "-10 mV"), "stopped near 0 mV: %s", iv.StopReason);
assert(c.Rin > 400 && c.Rin < 650, "Rin %.0f MOhm", c.Rin);
assert(iv.DeltaPA == 20, "step %g pA", iv.DeltaPA);
assert(min([sw.Vss]) < c.Vrest - 100 && min([sw.Vss]) > c.Vrest - 125, "bottom %.1f mV", min([sw.Vss]));
dv = diff([sw.Vss]);
fprintf("  spacing: %s mV\n", mat2str(round(dv, 1)));
assert(all(dv > 6 & dv < 14), "steps ~10 mV apart");
ok = [sw.I] ~= 0;
err = abs([sw(ok).Imeas] - [sw(ok).I]);
assert(all(err < 2 + 0.05 * abs([sw(ok).I])), "delivered currents: max error %.1f pA", max(err));

ev = readEPEvents(fullfile(saveDir, app.Acq.SessionName + "_events.jsonl"));
e = ev(ev.type == "smart iv", :);
fprintf("%d smart iv events: %s ... %s\n", height(e), e.label(1), e.label(end));
assert(endsWith(e.label(1), "start") && endsWith(e.label(end), "end"), "start and end events");
sweepEv = e(contains(e.label, "sweep"), :);
al = cellfun(@(d) string(d.aligned), sweepEv.details);
fprintf("  aligned: %s\n", strjoin(unique(al), ", "));
assert(height(sweepEv) == numel(sw) + 1, "a sweep event per sweep plus the probe");
assert(sum(al == "command readout") >= numel(sw) - 1 + 1, "aligned on the command readout");
assert(iv.SavedFile ~= "" && isfile(iv.SavedFile), "JSON saved");
[d, n] = fileparts(iv.SavedFile);
png = fullfile(d, n + ".png");
assert(isfile(png), "PNG saved");
copyfile(png, fullfile(fileparts(mfilename("fullpath")), "..", "docs", "smart_iv_model_cell.png"));
s = jsondecode(fileread(iv.SavedFile));
assert(numel(s.iv.I) == numel(sw), "JSON has the IV table");
fprintf("testSmartIVHardware: PASS\n");
end

function restoreAndClose(app, amp, mode0)
try, amp.setMode(mode0); fprintf("Channel %d back in %s\n", amp.Channel, amp.getMode()); catch e, fprintf(2, "Could not restore the mode: %s\n", e.message); end
delete(app);
end

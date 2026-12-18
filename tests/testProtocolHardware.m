function testProtocolHardware(saveDir)
%TESTPROTOCOLHARDWARE Run protocols through EPRig on the rig (channel 1, model cell).
%   Plays a 3-sweep family of small steps on ch1's command in the mode the
%   amplifier is already in (VC: -5, -10, -15 mV; IC: -20, -40, -60 pA; the
%   amplifier is not changed), while recording, and checks:
%     - the sweeps and the protocol start / end are logged with mode and
%       sensitivity, and the recording has no gap;
%     - the recorded responses scale 1 : 2 : 3 with the right sign;
%     - a pattern in the other clamp mode's units is refused before anything plays;
%     - Stop ends a protocol after the sweep that is playing;
%     - the output task is released: the scope runs afterwards.
%   Needs MultiClamp Commander running and a model cell on channel 1.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_proto")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
app = EPRig(SaveDir=saveDir, Visible=false);
cleanup = onCleanup(@() delete(app));
amp = app.Amplifiers([app.Amplifiers.Channel] == 1);
assert(~isempty(amp), "MultiClamp channel 1 is not open (Commander running?)");
mode = amp.getMode();
fprintf("Channel 1 is in %s\n", mode);
switch mode
    case "VC", units = "mV"; a0 = -5; other = "pA";
    case "IC", units = "pA"; a0 = -20; other = "mV";
    otherwise, error("Channel 1 is in %s: put it in VC or IC.", mode);
end

% a library just for this test
lib = EPLibrary("empty");
p = EPPattern.new("step", units);
p.trains = EPPattern.train(Delay=50, Width=200, Amplitude=a0);
lib.put("patterns", p);
q = EPPattern.new("wrong mode", other);
q.trains = EPPattern.train(Delay=10, Width=10, Amplitude=-1);
lib.put("patterns", q);
s = EPLibrary.newSweep("ch1 step"); s.outputs = struct("output", "ch1 command", "pattern", "step");
lib.put("sweeps", s);
s = EPLibrary.newSweep("ch1 wrong"); s.outputs = struct("output", "ch1 command", "pattern", "wrong mode");
lib.put("sweeps", s);
pr = EPLibrary.newProtocol("family");
st = EPLibrary.newStep("ch1 step"); st.repeats = 3; st.interval = 0.8;
st.change = struct("pattern", "step", "train", 1, "field", "amplitude", "step", a0);
pr.steps = st;
lib.put("protocols", pr);
pr = EPLibrary.newProtocol("long"); st.repeats = 5; pr.steps = st; lib.put("protocols", pr);
pr = EPLibrary.newProtocol("wrong"); pr.steps = EPLibrary.newStep("ch1 wrong"); lib.put("protocols", pr);
app.Protocols.setLibrary(lib);
lib = app.Protocols.Library;

% refused without a recording
try, app.runProtocol("family"); error("ran without recording"); catch e, assert(e.identifier == "EPRig:recording", e.message); end

app.startRecording();
t = tic; while app.Acq.ScansAcquired == 0 && toc(t) < 15, pause(0.1); end   % first blocks arrive late, in a burst
pause(3);
try, app.runProtocol("wrong"); error("wrong mode ran"); catch e, assert(e.identifier == "EPProtocolRunner:mode", e.message); end
fprintf("Wrong-mode pattern refused: %s\n", e.message);

app.runProtocol("family");
waitIdle(app, 10);
assert(app.Runner.Played == 3 && isempty(app.Runner.LastError), "family played 3 sweeps");
pause(0.5);

app.runProtocol("long");
t = tic; while app.Runner.Played < 1 && toc(t) < 5, pause(0.02); end
app.stopProtocol();
waitIdle(app, 5);
nLong = app.Runner.Played;
assert(nLong >= 1 && nLong <= 2, "stop after the sweep playing (played %d)", nLong);
pause(0.5);
app.stopRecording();

% events
ev = readEPEvents(fullfile(saveDir, app.Acq.SessionName + "_events.jsonl"));
st = ev(ev.type == "stim", :);
assert(height(st) == 3 + nLong, "stim events: %d", height(st));
pe = ev(ev.type == "protocol", :);
assert(isequal(pe.label', ["start family", "end family", "start long", "end long"]), "protocol events");
assert(pe.details{4}.how == "stopping" && pe.details{2}.played == 3, "end details");
d1 = st.details{2};
assert(d1.changeValue == 2 * a0 && d1.outputs.mode == mode && d1.outputs.sensitivity > 0, "sweep details");
fprintf("Logged: %s\n", strjoin(st.label(1:3), " | "));
fprintf("Sweep 2: %s %g, mode %s, sensitivity %g, peak %.3f V\n", d1.changeField, d1.changeValue, ...
    d1.outputs.mode, d1.outputs.sensitivity, d1.outputs.peakV);

% recorded responses
files = dir(fullfile(saveDir, app.Acq.SessionName + "_*.bin"));
assert(numel(files) == 1, "one file (no amplifier change)");
d = readEPData(fullfile(saveDir, files(1).name));
assert(size(d.data, 1) == app.Acq.ScansAcquired, "no gap");
% the command as the amplifier reports it: the ch1 output in the pattern's
% units (VC: 10 Vm in mV; IC: membrane current in pA)
icmd = find(startsWith(d.names, "ch1_") & d.units == units, 1);
assert(~isempty(icmd), "no ch1 output in %s", units);
iresp = find(startsWith(d.names, "ch1_") & d.units ~= units, 1);
fs = app.Acq.Rate;
v = d.data(:, icmd); base = median(v);
low = v < base + a0 / 2;                       % a0 < 0
on = find(diff(low) > 0) + 1; off = find(diff(low) < 0) + 1;
assert(numel(on) == 3 + nLong && numel(off) == numel(on), "found %d pulses", numel(on));
amp3 = arrayfun(@(k) median(v(on(k) + 20 : off(k) - 20)) - base, 1:numel(on));
wid = (off - on)' / fs * 1e3;
fprintf("Delivered (%s): %s %s, widths %s ms\n", d.names(icmd), mat2str(amp3, 3), units, mat2str(wid, 4));
assert(all(abs(amp3(1:3) - a0 * [1 2 3]) < 0.05 * abs(a0) * [1 2 3] + 0.3), "delivered amplitudes");
assert(all(abs(wid - 200) < 1), "pulse widths");
% the logged scans: pulse onset = sweep start + 50 ms delay
lagMs = (on' - 1 - st.scan' - round(0.05 * fs)) / fs * 1e3;
fprintf("Onset - logged scan - delay: %s ms\n", mat2str(lagMs, 3));
assert(all(abs(lagMs) < 25), "logged scans match the onsets");
gaps = diff(on(1:3))' / fs;
fprintf("Intervals: %s s (planned 0.8)\n", mat2str(gaps, 3));
assert(all(abs(gaps - 0.8) < 0.15), "sweep intervals (software timed)");
% the cell's response, for information (ch1's primary was slow after the 12-18 power cycle)
y = d.data(:, iresp);
r = arrayfun(@(k) median(y(off(k) - 500 : off(k) - 20)) - median(y(on(k) - 500 : on(k) - 20)), 1:3);
if mode == "VC", expect = a0 * 1e-3 / 510e6 * 1e12; else, expect = a0 * 1e-12 * 500e6 * 1e3; end
fprintf("Response (%s), last 50 ms of each pulse: %s %s; a 500 MOhm model cell gives about %.1f per step\n", ...
    d.names(iresp), mat2str(r, 3), d.units(iresp), expect);

% the AOs are free again: the scope runs
assert(isempty(app.Runner.Stimulator), "output task released");
u = app.controls(); u.scopeCh(1).Value = true;
app.startScope(); pause(2);
assert(app.Scope.IsRunning, "scope runs after the protocol");
app.stopScope();
fprintf("testProtocolHardware: PASS\n");
end

function waitIdle(app, timeout)
t = tic;
while app.Runner.isRunning() && toc(t) < timeout, pause(0.05); end
assert(~app.Runner.isRunning(), "protocol did not finish in %g s", timeout);
end

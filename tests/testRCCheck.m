function testRCCheck(saveDir)
%TESTRCCHECK RC check while recording, through EPRig (model cells on both channels).
%   Measures each channel with the scope first, then records with the RC
%   check every 2 s and checks:
%     - checks are analysed on both channels, aligned on the amplifier's
%       command readout, and logged as "rccheck" events;
%     - Rt agrees with the scope; in a cell (VC, fit) Rs and Cm too;
%     - the check pauses while a protocol runs and resumes after it.
%   Drives the command outputs with the scope's test pulse; amplifier settings unchanged.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_rc")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
app = EPRig(SaveDir=saveDir, Visible=false);
cleanup = onCleanup(@() delete(app));
u = app.controls();
chans = [app.Amplifiers.Channel];
fprintf("Channels %s, modes %s\n", mat2str(chans), strjoin(arrayfun(@(a) a.getMode(), app.Amplifiers), " "));

% the scope's numbers
for s = u.scopeCh, s.Value = true; end
app.startScope(); pause(5);
sc = app.Scope.Results;
app.stopScope();
for r = sc, fprintf("scope ch%d: %s\n", r.channel, oneLine(r)); end

% record with the RC check every 2 s
u.rcPeriod.Value = 2;
u.rcOn.Value = true;
app.startRecording();
t = tic; while app.Acq.ScansAcquired == 0 && toc(t) < 15, pause(0.1); end
pause(7);
rc = app.RC;
assert(~isempty(rc) && rc.IsRunning, "RC check running");
res = rc.Results;
fprintf("%d checks played, %d results\n", rc.Count, numel(rc.History));
if ~isempty(rc.LastError), fprintf("RC check error: %s\n", getReport(rc.LastError, "basic")); end
assert(numel(res) == numel(chans), "a result per channel");
for r = res
    fprintf("RC    ch%d: %s  (aligned on %s)\n", r.channel, oneLine(r), r.aligned);
    s = sc([sc.channel] == r.channel);
    if ~(s.Rt > 0 && s.Rt < 5e9), fprintf("  ch%d: no cell on the scope either (Rt %.0f MOhm): not compared\n", r.channel, s.Rt / 1e6); continue; end
    assert(r.aligned == "command readout", "ch%d aligned on %s", r.channel, r.aligned);
    assert(abs(r.Rt / s.Rt - 1) < 0.15, "ch%d Rt %.0f vs scope %.0f MOhm", r.channel, r.Rt / 1e6, s.Rt / 1e6);
    if r.mode == "VC" && s.fitOK && r.fitOK
        assert(abs(r.Rs / s.Rs - 1) < 0.15 && abs(r.Cm / s.Cm - 1) < 0.15, "ch%d Rs/Cm match the scope", r.channel);
    end
end
fprintf("RC check readout:\n%s\n", u.rcInfo.Text);
assert(contains(u.rcInfo.Text, "Rt") || contains(u.rcInfo.Text, "Rin"), "readout shown");

% pauses during a protocol
lib = EPLibrary("empty");
mode1 = app.Amplifiers(1).getMode();
if mode1 == "VC", p = EPPattern.new("tiny", "mV"); else, p = EPPattern.new("tiny", "pA"); end
p.trains = EPPattern.train(Delay=10, Width=20, Amplitude=-2);
lib.put("patterns", p);
s = EPLibrary.newSweep("sw"); s.outputs = struct("output", sprintf("ch%d command", chans(1)), "pattern", "tiny"); lib.put("sweeps", s);
pr = EPLibrary.newProtocol("short"); st = EPLibrary.newStep("sw"); st.repeats = 4; st.interval = 1.5; pr.steps = st; lib.put("protocols", pr);
app.Protocols.setLibrary(lib);
n0 = rc.Count;
app.runProtocol("short");
assert(rc.Suspended, "RC check paused");
t = tic; while app.Runner.isRunning() && toc(t) < 10, pause(0.05); end
assert(rc.Count == n0, "no checks during the protocol");
assert(~rc.Suspended, "RC check resumed");
pause(3.5);
assert(rc.Count > n0, "checks resume after the protocol");
app.stopRecording();

ev = readEPEvents(fullfile(saveDir, app.Acq.SessionName + "_events.jsonl"));
rce = ev(ev.type == "rccheck", :);
pe = ev(ev.type == "protocol", :);
inProto = rce.scan > pe.scan(1) & rce.scan < pe.scan(2);
assert(height(rce) >= 2 * numel(chans) && ~any(inProto), "rccheck events, none during the protocol");
fprintf("%d rccheck events, e.g. %s: Rt %.0f MOhm\n", height(rce), rce.label(1), rce.details{1}.Rt / 1e6);
fprintf("testRCCheck: PASS\n");
end

function s = oneLine(r)
if r.mode == "VC"
    s = sprintf("VC Rt %.0f MOhm, Rs %.1f MOhm, Rm %.0f MOhm, Cm %.1f pF", r.Rt / 1e6, r.Rs / 1e6, r.Rm / 1e6, r.Cm * 1e12);
else
    s = sprintf("%s Rin %.0f MOhm, tau %.1f ms, Cm %.1f pF", r.mode, r.Rt / 1e6, r.tau * 1e3, r.Cm * 1e12);
end
end

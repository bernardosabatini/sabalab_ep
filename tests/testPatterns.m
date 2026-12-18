function testPatterns()
%TESTPATTERNS Output patterns, sweeps and protocols without hardware:
%   waveform shapes, sums, steps, TTL, the library JSON round trip, checks,
%   protocol plans and the conversion to volts (modes, sensitivities, lines).
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
rate = 10000;
ok = 0;
    function pass(msg), ok = ok + 1; fprintf("  ok  %s\n", msg); end

%% trains
p = EPPattern.new("a", "pA");
p.trains = EPPattern.train(Delay=5, Number=3, Period=10, Width=2, Amplitude=-100, Step=25);
y = EPPattern.build(p, rate);
assert(y(1) == 0, "first sample at baseline");
assert(numel(y) == round((5 + 20 + 2 + 10) * 10) + 2, "auto length = last end + 10 ms");
on = find(diff([0; y ~= 0]) > 0);
assert(isequal(on', [52 152 252]), "onsets at 5, 15, 25 ms (+2 samples)");
assert(isequal(y(on)', [-100 -75 -50]), "amplitude steps per pulse");
assert(sum(y == -100) == 20, "width 2 ms = 20 samples");
pass("square train with amplitude step");

p.trains = EPPattern.train(Delay=0, Width=1, Amplitude=10, Shape="ramp up");
y = EPPattern.build(p, rate);
assert(abs(y(2) - 1) < 1e-12 && y(11) == 10 && y(12) == 0, "ramp up 0 -> A");
p.trains.shape = "ramp down";
y = EPPattern.build(p, rate);
assert(y(2) == 10 && abs(y(11) - 1) < 1e-12, "ramp down A -> 0");
pass("ramps");

p = EPPattern.new("sum", "mV");
p.baseline = -5;
p.trains = [EPPattern.train(Delay=10, Width=100, Amplitude=-20), ...
    EPPattern.train(Delay=50, Number=2, Period=20, Width=5, Amplitude=10)];
y = EPPattern.build(p, rate);
assert(y(1) == -5 && y(102) == -25 && y(502) == -15 && y(702) == -15 && y(602) == -25, "trains add on the baseline");
assert(EPPattern.lengthMs(p) == 120, "length from the longest train");
p.length = 300;
assert(numel(EPPattern.build(p, rate)) == 3002, "explicit length");
pass("sum of trains, baseline, length");

d = EPPattern.new("ttl", "TTL");
d.trains = [EPPattern.train(Delay=1, Width=3, Amplitude=0), EPPattern.train(Delay=2, Width=3)];
y = EPPattern.build(d, rate);
assert(all(ismember(y, [0 1])) && sum(y) == 40, "TTL trains OR together (1-6 ms high)");
pass("TTL");

bad = EPPattern.new("bad", "mV");
bad.trains = EPPattern.train(Number=3, Period=5, Width=5);
assert(~isempty(EPPattern.validate(bad)), "width >= period is an error");
q = EPPattern.change(p, 1, "amplitude", 30);
assert(q.trains(1).amplitude == 10, "change adds to a field");
pass("validate, change");

%% library
lib = EPLibrary("example");
assert(numel(lib.Patterns) >= 3 && numel(lib.Protocols) >= 1, "examples");
lib.put("patterns", p);
lib.put("patterns", d);
s = EPLibrary.newSweep("both");
s.outputs = [struct("output", "ch1 command", "pattern", "sum"), struct("output", "laser", "pattern", "ttl"), ...
    struct("output", "stim 1", "pattern", "paired pulse 50 ms")];
lib.put("sweeps", s);
pr = EPLibrary.newProtocol("fam");
st = EPLibrary.newStep("both"); st.repeats = 4; st.interval = 1.5;
st.change = struct("pattern", "sum", "train", 1, "field", "amplitude", "step", -10);
pr.steps = [st, EPLibrary.newStep("VC test")];
lib.put("protocols", pr);
f = fullfile(tempdir, "sabalab_ep_lib_test.json");
lib.save(f);
lib2 = EPLibrary(f);
assert(isequal(lib2.names("patterns"), lib.names("patterns")) && isequal(lib2.names("protocols"), lib.names("protocols")), "names round trip");
assert(isequal(lib2.pattern("sum"), lib.pattern("sum")), "pattern round trip");
assert(isequal(lib2.pattern("IV step"), lib.pattern("IV step")), "single-train pattern round trip");
assert(isequal(lib2.sweep("both"), lib.sweep("both")) && isequal(lib2.sweep("VC test"), lib.sweep("VC test")), "sweep round trip");
assert(isequal(lib2.protocol("fam"), lib.protocol("fam")), "protocol round trip");
delete(f);
pass("library JSON round trip");

lib.put("patterns", setfield(lib.pattern("sum"), "name", "sum2"), "sum"); %#ok<SFLD>
assert(lib.sweep("both").outputs(1).pattern == "sum2" && lib.protocol("fam").steps(1).change.pattern == "sum2", "rename follows");
try, lib.put("patterns", setfield(p, "name", "ttl"), "sum2"); error("no clash"); catch e, assert(e.identifier == "EPLibrary:name"); end %#ok<SFLD>
pass("rename updates references, clashes refused");

%% plan
pl = lib.plan("fam");
assert(numel(pl) == 5 && isequal([pl.start], [0 1.5 3 4.5 6]), "plan times");
assert(isequal([pl(1:4).value], [-20 -30 -40 -50]) && isnan(pl(5).value), "per-repeat change");
pass("plan");

%% outputs and checks
c = rigConfig("defaults");
c.outputs = [struct("name", "stim 1", "line", "ao2", "units", "V", "scale", 1), ...
    struct("name", "laser", "line", "port0/line1", "units", "TTL", "scale", 1)];
outs = rigOutputs(c);
assert(isequal([outs.name], ["ch1 command", "ch2 command", "stim 1", "laser"]) && isequal([outs.kind], ["amp", "amp", "ao", "do"]), "rigOutputs");
[errs, ~] = lib.check(outs);
assert(isempty(errs), "library checks clean: " + strjoin(errs, "; "));
s2 = s; s2.name = "wrong"; s2.outputs(2).output = "stim 1";     % TTL pattern on an analog output
[errs, ~] = lib.checkSweep(s2, outs);
assert(any(contains(errs, "takes V")), "units mismatch found");
st.interval = 0.05; pr2 = pr; pr2.name = "tight"; pr2.steps = st;
assert(any(contains(lib.checkProtocol(pr2), "longer than the interval")), "interval check");
pass("rigOutputs, checks");

%% to volts
[Y, o] = lib.sweepValues("both", rate, pl(2).patch);
cols.ao = ["ao0", "ao2"]; cols.do = "port0/line1";
amp = @(ch) struct("mode", "VC", "sens", 0.02);
[V, info] = EPProtocolRunner.toVolts(Y, o, outs, cols, amp);
assert(size(V, 2) == 3, "columns: ao0 ao2 line1");
assert(abs(min(V(:, 1)) - (-5 - 30) * 1e-3 / 0.02) < 1e-12, "mV / sensitivity, with the changed amplitude");
assert(max(V(:, 2)) == 5 && all(ismember(V(:, 3), [0 1])), "V and TTL");
assert(info(1).mode == "VC" && info(1).sensitivity == 0.02, "info");
try
    EPProtocolRunner.toVolts(Y, o, outs, cols, @(ch) struct("mode", "IC", "sens", 4e-10));
    error("no mode error");
catch e
    assert(e.identifier == "EPProtocolRunner:mode", e.message);
end
q = lib.pattern("sum2"); q.trains(1).amplitude = -500; lib.put("patterns", q);
try
    [Y, o] = lib.sweepValues("both", rate);
    EPProtocolRunner.toVolts(Y, o, outs, cols, amp);
    error("no range error");
catch e
    assert(e.identifier == "EPProtocolRunner:range", e.message);
end
[Y, o] = lib.sweepValues("IV family", rate);
V = EPProtocolRunner.toVolts(Y, o, outs, struct("ao", "ao0", "do", strings(1, 0)), @(ch) struct("mode", "IC", "sens", 4e-10));
assert(abs(min(V) - (-100e-12 / 4e-10)) < 1e-12, "pA / sensitivity");
pass("toVolts: units, mode check, range check");

%% settings JSON keeps outputs and marker line
c.markerLine = "port0/line8";
f = fullfile(tempdir, "sabalab_ep_rig_test.json");
saveRigConfig(c, f);
c2 = rigConfig(f);
delete(f);
assert(isequal(c2.outputs, c.outputs) && c2.markerLine == "port0/line8", "outputs round trip");
c.outputs = c.outputs(1); saveRigConfig(c, f); c2 = rigConfig(f); delete(f);
assert(isequal(c2.outputs, c.outputs), "one output round trip");
pass("rig settings: outputs, marker line");

fprintf("testPatterns: %d checks passed. PASS\n", ok);
end

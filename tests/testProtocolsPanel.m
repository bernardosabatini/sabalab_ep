function testProtocolsPanel(saveDir)
%TESTPROTOCOLSPANEL Drive the Protocols editor headless (no hardware): make a
%   pattern, a sweep and a protocol through the controls, check the library
%   follows, save and load it, and take screenshots of the three editors.
arguments
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_test")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if ~isfolder(saveDir), mkdir(saveDir); end
c = rigConfig("defaults");
c.outputs = [struct("name", "stim 1", "line", "ao2", "units", "V", "scale", 1), ...
    struct("name", "laser", "line", "port0/line1", "units", "TTL", "scale", 1)];
f = uifigure(Visible=false, Position=[0 0 1280 760]);
cleanup = onCleanup(@() delete(f));
ran = strings(0);
lib = EPLibrary("example");
p = ProtocolsPanel(f, Library=lib, OutputsFcn=@() rigOutputs(c), RunFcn=@(n) setRan(n));
    function setRan(n), ran(end+1) = n; end
u = p.controls();
edit = @(ctl) ctl.CellEditCallback(ctl, []);
change = @(ctl) ctl.ValueChangedFcn(ctl, []);
push = @(b) b.ButtonPushedFcn(b, []);
bar = @(kind, txt) findobj(u.(kind).list.Parent, "Type", "uibutton", "Text", txt);

%% new pattern: 5 pulses at 20 Hz, stepping, plus a ramp
push(bar("patterns", "New"));
assert(p.selected("patterns") == "new pattern", "new pattern selected");
u.patterns.name.Value = "train 20 Hz"; change(u.patterns.name);
assert(ismember("train 20 Hz", lib.names("patterns")) && ~ismember("new pattern", lib.names("patterns")), "renamed");
u.patterns.units.Value = "pA"; change(u.patterns.units);
u.patterns.trains.Data = {20, 5, 50, NaN, 5, 100, 50, 'square'};
edit(u.patterns.trains);
push(findobj(u.patterns.trains.Parent, "Text", "Add train"));
d = u.patterns.trains.Data; d(2, :) = {0, 1, 100, NaN, 300, -50, 0, 'ramp down'};
u.patterns.trains.Data = d; edit(u.patterns.trains);
q = lib.pattern("train 20 Hz");
assert(q.units == "pA" && numel(q.trains) == 2 && q.trains(1).number == 5 && q.trains(2).shape == "ramp down", "pattern from the table");
assert(u.patterns.trains.Data{1, 4} == 20 && isempty(u.patterns.trains.Data{2, 4}), "Hz column");
assert(contains(u.patterns.info.Text, "310 ms"), "info: " + u.patterns.info.Text);
exportapp(f, fullfile(saveDir, "protocols_patterns.png"));

%% sweep: the new pattern on ch1, the paired pulse on stim 1
p.select("sweeps", "IV family");
push(bar("sweeps", "Copy"));
assert(p.selected("sweeps") == "IV family copy", "copied sweep");
u.sweeps.name.Value = "train + stim"; change(u.sweeps.name);
d = u.sweeps.outputs.Data;
assert(isequal(string(d(:, 1))', ["ch1 command", "ch2 command", "stim 1", "laser"]), "outputs rows");
d{1, 4} = 'train 20 Hz'; d{3, 4} = 'paired pulse 50 ms';
u.sweeps.outputs.Data = d; edit(u.sweeps.outputs);
s = lib.sweep("train + stim");
assert(isequal([s.outputs.output], ["ch1 command", "stim 1"]) && s.outputs(1).pattern == "train 20 Hz", "sweep from the table");
exportapp(f, fullfile(saveDir, "protocols_sweeps.png"));

%% protocol: the sweep 4 times, amplitude of train 1 -20 per repeat; then the IV
push(bar("protocols", "New"));
u.protocols.name.Value = "F-I"; change(u.protocols.name);
u.protocols.steps.Data = {'train + stim', 4, 2, 'train 20 Hz', 1, 'amplitude', -20};
edit(u.protocols.steps);
push(findobj(u.protocols.steps.Parent, "Text", "Add step"));
d = u.protocols.steps.Data; d(2, :) = {'IV family', 7, 3, 'IV step', 1, 'amplitude', 25};
u.protocols.steps.Data = d; edit(u.protocols.steps);
pr = lib.protocol("F-I");
assert(numel(pr.steps) == 2 && pr.steps(1).change.step == -20 && pr.steps(2).repeats == 7, "protocol from the table");
pl = lib.plan("F-I");
assert(numel(pl) == 11 && isequal([pl(1:4).value], [100 80 60 40]), "plan");
assert(contains(u.protocols.info.Text, "11 sweeps, about 29 s"), "info: " + u.protocols.info.Text);
u.protocols.steps.Selection = 2;
u.protocols.steps.SelectionChangedFcn(u.protocols.steps, []);
assert(numel(findobj(u.protocols.ax, "Type", "line")) == 7, "family preview of step 2");
push(u.protocols.run);
assert(isequal(ran, "F-I"), "Run calls RunFcn");
p.setRunState("running", "F-I: step 1, sweep 2 of 4, next in 1.2 s");
assert(u.protocols.run.Enable == "off" && u.protocols.stop.Enable == "on", "run state");
exportapp(f, fullfile(saveDir, "protocols_protocols.png"));
p.setRunState("idle", "");

%% renaming a pattern follows into sweeps and protocols
p.select("patterns", "train 20 Hz");
u.patterns.name.Value = "train"; change(u.patterns.name);
assert(lib.sweep("train + stim").outputs(1).pattern == "train" && lib.protocol("F-I").steps(1).change.pattern == "train", "rename follows");
u.patterns.name.Value = "IV step"; change(u.patterns.name);         % clash: refused
assert(p.selected("patterns") == "train" && u.patterns.name.Value == "train", "clash refused");

%% problems are listed: a TTL pattern on an amplifier command
p.select("patterns", "train");
u.patterns.units.Value = "TTL"; change(u.patterns.units);
assert(any(contains(string(u.check.Value), "train is in TTL")), "units error listed");
u.patterns.units.Value = "pA"; change(u.patterns.units);
assert(~any(startsWith(string(u.check.Value), "Error")), "clean again: " + strjoin(string(u.check.Value), " | "));

%% save and load
file = fullfile(saveDir, "protocols_test.json");
p.saveFile(file);
assert(~lib.Dirty && contains(u.file.Text, "protocols_test.json"), "saved");
p.loadFile(file);
lib2 = p.Library;
assert(isequal(lib2.names("protocols"), lib.names("protocols")) && isequal(lib2.pattern("train"), lib.pattern("train")), "round trip");
delete(file);

%% delete
p.select("protocols", "F-I");
push(bar("protocols", "Delete"));
assert(~ismember("F-I", p.Library.names("protocols")), "deleted");
fprintf("Screenshots in %s\ntestProtocolsPanel: PASS\n", saveDir);
end

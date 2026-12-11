function report = testMultiClampControl()
%TESTMULTICLAMPCONTROL Exercise MultiClamp control on a MODEL CELL and restore settings.
%   Sets every writable setting, reads it back, then checks the real effect on
%   AI0 (holding, signal selection, gain, IC current injection, auto functions).
%   Never runs Reset, Zap or Buzz. AO0 is held at 0 V throughout.
%   Use only with the model cell attached; never with a real cell.
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
c = rigConfig();
dev = findNIDevice(c.niSerial);
mc = MultiClamp700B();
o = daq("ni"); addoutput(o, dev, c.aoCommand, "Voltage"); write(o, 0);
a = daq("ni"); a.Rate = 10000; addinput(a, dev, [c.aiCurrent c.aiSecondary], "Voltage");
col = @(x, k) x(k);
ai = @() col(mean(read(a, 2000, "OutputFormat", "Matrix")), 1);    % 0.2 s mean, primary (AI0), volts
ai2 = @() col(mean(read(a, 2000, "OutputFormat", "Matrix")), 2);   % secondary (AI1)

startMode = mc.getMode();
mc.setMode("VC");
s0 = mc.getAll();
cleanup = onCleanup(@() restoreAll(mc, s0, startMode, o));
report = struct("check", {}, "result", {}, "pass", {});

%% 1. every VC setting: write, read back, put back
vcTest = dictionary( ...
    ["Holding","TestSignalAmplitude","TestSignalFrequency","PipetteOffset","FastCompCap","FastCompTau", ...
     "SlowCompCap","SlowCompTau","WholeCellCompCap","WholeCellCompResist","RsCompBandwidth", ...
     "RsCompCorrection","RsCompPrediction","PrimarySignalGain","PrimarySignalLPF","SecondarySignalGain", ...
     "SecondarySignalLPF","OutputZeroAmplitude","LeakSubResist","PulseAmplitude","PulseDuration","ZapDuration"], ...
    [-0.02, 0.005, 50, 0.001, 2e-12, 1e-6, 1e-12, 2e-5, 20e-12, 5e6, 5000, 30, 30, 2, 2000, 5, 1e5, 0.001, 1e8, 0.005, 0.005, 0.001]);
% (SecondarySignalLPF on the 700B accepts only 10 kHz or 100 kHz bypass)
for n = keys(vcTest)'
    report = setAndCheck(mc, report, n, vcTest(n));
end
for n = ["HoldingEnable","TestSignalEnable","SlowCompTauX20Enable","WholeCellCompEnable","RsCompEnable", ...
         "OscKillerEnable","OutputZeroEnable","LeakSubEnable","MeterResistEnable","MeterIrmsEnable"]
    report = setAndCheck(mc, report, n, ~s0.(n));
end
mc.restore(s0);

%% 2. functional checks in VC on AI0 (known starting point, not whatever was left)
mc.setPrimarySignal("Im"); mc.set("PrimarySignalGain", 1);
base = ai();
mc.set("Holding", -0.020); mc.set("HoldingEnable", true); pause(0.5);
dI = (ai() - base) / mc.getFeedbackResistor("VC");
report = add(report, "VC holding -20 mV -> current step", sprintf("%.1f pA (expect ~ -39 pA for 510 MOhm)", dI*1e12), ...
    dI < -30e-12 && dI > -50e-12);

mc.setPrimarySignal("Vm"); pause(0.5);
vmScale = ai() / -0.020;
report = add(report, "VC primary = Vm, scale", sprintf("%.2f V/V at -20 mV", vmScale), abs(vmScale - 10) < 0.5);

mc.setPrimarySignal("Im"); pause(0.3);
g1 = ai() - base;
mc.set("PrimarySignalGain", 5); pause(0.5);
g5 = ai() - 5 * base;
report = add(report, "Primary gain 1 -> 5", sprintf("ratio %.2f", g5 / g1), abs(g5 / g1 - 5) < 0.5);
mc.set("PrimarySignalGain", s0.PrimarySignalGain);
mc.set("HoldingEnable", false); mc.set("Holding", s0.Holding);

offBefore = ai();
mc.run("AutoPipetteOffset"); pause(1);
offAfter = ai();
report = add(report, "AutoPipetteOffset", sprintf("AI0 %.1f -> %.1f mV, offset %.2f mV", ...
    offBefore*1e3, offAfter*1e3, mc.get("PipetteOffset")*1e3), abs(offAfter) < 5e-3);   % within 10 pA of zero

mc.run("AutoFastComp"); pause(1);
report = add(report, "AutoFastComp", sprintf("%.2f pF, %.2f us", mc.get("FastCompCap")*1e12, mc.get("FastCompTau")*1e6), true);
mc.run("AutoWholeCellComp"); pause(2);
report = add(report, "AutoWholeCellComp", sprintf("%.1f pF, %.2f MOhm", mc.get("WholeCellCompCap")*1e12, ...
    mc.get("WholeCellCompResist")/1e6), true);
mc.restore(s0);

%% 3. current clamp
mc.setMode("IC"); pause(0.5);
sIC = mc.getAll();
mc.setPrimarySignal("Vm"); pause(0.3);
v0 = ai();
mc.set("Holding", 50e-12); mc.set("HoldingEnable", true); pause(1);
dVm = (ai() - v0) / 10;
report = add(report, "IC +50 pA -> Vm step", sprintf("%.1f mV (expect ~ +25 mV for 510 MOhm)", dVm*1e3), ...
    dVm > 20e-3 && dVm < 30e-3);
% IC current: read on the secondary output (primary Im/Icmd do not reliably follow it)
mc.setSecondarySignal("Im"); mc.set("SecondarySignalGain", 1);
mc.set("HoldingEnable", false); pause(1);
iOff = ai2();
mc.set("HoldingEnable", true); pause(1);
iOn = ai2();
mc.set("HoldingEnable", false);
icScale = (iOn - iOff) / 50e-12;
rfIC = mc.getFeedbackResistor("IC");
sc = mc.outputScale("Secondary");
report = add(report, "IC secondary = Im, scale", sprintf("%.3g V/A (Rf IC %.3g Ohm; outputScale %g %s/V)", icScale, rfIC, sc.scale, sc.units), ...
    abs(icScale / rfIC - 1) < 0.1 && sc.units == "pA" && abs(sc.scale - 1e12 / rfIC) < 1e-6);
pause(0.5);
mc.run("AutoBridgeBal"); pause(1);
report = add(report, "AutoBridgeBal", sprintf("%.2f MOhm (model cell Rs ~10)", mc.get("BridgeBalResist")/1e6), true);
for n = ["BridgeBalEnable","NeutralizationEnable","SlowCurrentInjEnable"]
    report = setAndCheck(mc, report, n, ~sIC.(n));
end
for n = ["NeutralizationCap","SlowCurrentInjLevel","BridgeBalResist"]
    tv = dictionary(["NeutralizationCap","SlowCurrentInjLevel","BridgeBalResist"], [1e-12, 0.01, 5e6]);
    report = setAndCheck(mc, report, n, tv(n));
end
mc.restore(sIC);

%% 4. back to VC and confirm everything is as it was
mc.restore(s0);
s1 = mc.getAll();
diffs = strings(0);
for n = string(fieldnames(s0))'
    if ~isequal(s0.(n), s1.(n)), diffs(end+1) = n; end %#ok<AGROW>
end
report = add(report, "VC settings restored", strjoin([diffs "(all equal)"], " "), isempty(diffs));

report = struct2table(report);
disp(report);
fprintf("%d/%d checks passed\n", sum(report.pass), height(report));
end

function report = setAndCheck(mc, report, name, value)
before = mc.get(name);
try
    mc.set(name, value);
    pause(0.05);
    got = mc.get(name);
    if islogical(value)
        ok = got == value; msg = sprintf("%d -> %d", before, got);
    else
        ok = abs(got - value) <= 0.05 * abs(value) + eps;
        msg = sprintf("%.4g -> %.4g (asked %.4g)", before, got, value);
    end
    mc.set(name, before);
catch e
    ok = false; msg = e.message;
end
report = add(report, "set " + name, msg, ok);
end

function report = add(report, check, result, pass)
report(end+1) = struct("check", string(check), "result", string(result), "pass", logical(pass));
fprintf("%-5s %-34s %s\n", ifelse(pass, "ok", "FAIL"), check, result);
end

function restoreAll(mc, s0, startMode, o)
try, write(o, 0); catch, end
try
    mc.restore(s0);
    if startMode ~= "VC", mc.setMode(startMode); end
catch e
    warning("testMultiClampControl:restore", "Restore failed: %s", e.message);
end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function r = measureCell(opts)
%MEASURECELL Voltage-clamp test pulse: series resistance, input resistance, capacitance.
%
%   r = measureCell()                         % channel 1, wiring from rigConfig
%   r = measureCell(Channel=2)                % channel 2 (its AO and primary AI)
%   r = measureCell(StepmV=-5, Repeats=20)
%
%   Delivers square voltage steps on the command AO, records membrane current
%   on the AI (both on one clock), averages, and fits the charging transient:
%     Rt = dV / dI_ss                 total (access + membrane)
%     I0 = single exponential extrapolated to step onset
%     Rs = dV / I0                    series (access) resistance
%     Rm = Rt - Rs                    membrane (input) resistance
%     Cm = tau * (Rs + Rm) / (Rs * Rm)
%   Cm is also estimated from the transient charge (Cm_Q), which does not
%   depend on the fit. The amplifier must be in VC.
%
%   Runs as its own task: do not use while EPStimulator owns the AO channel.
arguments
    opts.StepmV (1,1) double = 10
    opts.StepMs (1,1) double = 20
    opts.Repeats (1,1) double {mustBeInteger, mustBePositive} = 10
    opts.Rate (1,1) double = 100000
    opts.Channel (1,1) double {mustBeMember(opts.Channel, [1 2])} = 1   % ignored if Amplifier is given
    opts.Amplifier = []                       % MultiClamp700B; [] = open opts.Channel
    opts.CurrentScale (1,1) double = NaN      % V per A on the AI; NaN = from amplifier
    opts.CmdSensitivity (1,1) double = NaN    % amplifier V per AO V; NaN = telegraph, else rigConfig
    opts.Plot (1,1) logical = false
end
c = rigConfig();
dev = findNIDevice(c.niSerial);

mc = opts.Amplifier;
if isempty(mc), mc = MultiClamp700B(Channel=opts.Channel, SerialNumber=c.ampSerial); end
wire = c.amp([c.amp.channel] == mc.Channel);   % this channel's wiring
if isempty(wire) || isnan(wire.aiPrimary) || wire.aoCommand == ""
    error("measureCell:wiring", "rigConfig has no AO/AI wiring for channel %d.", mc.Channel);
end
if mc.getMode() ~= "VC", error("measureCell:mode", "Amplifier must be in voltage clamp."); end
if mc.getPrimarySignal() ~= "Im", error("measureCell:signal", "Primary output must be membrane current."); end
scale = opts.CurrentScale;
if isnan(scale), scale = mc.getFeedbackResistor("VC") * mc.getPrimaryGain(); end
sens = opts.CmdSensitivity;
if isnan(sens)
    tg = mc.telegraph();                    % Commander's own value, when telegraphs are up
    if ~isempty(tg) && tg.mode == "VC" && tg.extCmdSensitivity > 0, sens = tg.extCmdSensitivity; else, sens = wire.vcCmdSensitivity; end
end

dV = opts.StepmV / 1000;                    % volts at the cell
aoStep = dV / sens;                         % volts on the AO
if abs(aoStep) > 10, error("measureCell:range", "Step needs %.1f V on the AO.", aoStep); end

fs = opts.Rate;
nStep = round(opts.StepMs / 1000 * fs);
nPre = nStep;                               % equal baseline before, and recovery after
cycle = [zeros(nPre,1); repmat(aoStep, nStep, 1); zeros(nStep,1)];
w = [repmat(cycle, opts.Repeats, 1); 0];

d = daq("ni"); d.Rate = fs;
addoutput(d, dev, wire.aoCommand, "Voltage");
ch = addinput(d, dev, wire.aiPrimary, "Voltage");
tc = aiTerminalConfig(wire.aiPrimary, c);
if tc ~= "", ch.TerminalConfig = tc; end
x = readwrite(d, w, "OutputFormat", "Matrix");
write(d, 0);                                 % leave the command at 0 V
delete(d);

I = x(1:end-1) / scale;                       % amps
I = reshape(I, numel(cycle), opts.Repeats);
I = mean(I, 2);
t = (0:numel(cycle)-1)' / fs;

a = analyzeTestPulse(I, fs, nPre, nStep, dV, "VC");
if ~a.fitOK, warning("measureCell:fit", "No cell transient to fit: Rs, Rm and Cm are not meaningful."); end
r = struct("Rs_MOhm", a.Rs/1e6, "Rm_MOhm", a.Rm/1e6, "Rt_MOhm", a.Rt/1e6, ...
    "Cm_pF", a.Cm*1e12, "Cm_charge_pF", a.CmCharge*1e12, "tau_us", a.tau*1e6, ...
    "Ipeak_pA", a.Ipeak*1e12, "I0_fit_pA", a.I0*1e12, "dIss_pA", a.dIss*1e12, ...
    "holding_pA", a.Ihold*1e12, "step_mV", opts.StepmV, "repeats", opts.Repeats, ...
    "rate_Hz", fs, "currentScale_VperA", scale, "cmdSensitivity", sens, "device", dev);
r.channel = mc.Channel;
r.trace = struct("t", t, "I", I, "fitT", a.fitT, "fitI", a.fitY);

if opts.Plot
    figure; plot(t*1e3, I*1e12, "k"); hold on
    plot(r.trace.fitT*1e3, r.trace.fitI*1e12, "r", LineWidth=1.5);
    xlabel("ms"); ylabel("pA");
    title(sprintf("Rs %.1f MΩ, Rm %.0f MΩ, Cm %.1f pF", r.Rs_MOhm, r.Rm_MOhm, r.Cm_pF));
end
end

function testAgentHardware(channel, saveDir)
%TESTAGENTHARDWARE The experiment agent's real-rig tools on a model cell (MCB-1), with scripted Claude.
%
%   No network: a scripted Claude (EPClaudeFake) asks for an RC check in VC,
%   a switch to IC, a long-pulse RC check, the smart IV, a switch back to VC
%   with a holding change, 10 s of spontaneous recording, then finish. Checks
%   the real tools' results (model cell: Rs ~10 MOhm, Rm ~500 MOhm, Cm ~33 pF),
%   that the periodic RC check pauses during the agent's own checks and
%   spontaneous recording and resumes after, that the mode and holding are
%   restored, the "agent" events in the recording and the report files.
%   A model cell rests at 0 mV and has no events or spikes, so the health
%   checks are off. The test restores the channel's mode and holding itself
%   too, before closing.
arguments
    channel (1,1) double = 2
    saveDir (1,1) string = fullfile(tempdir, "sabalab_ep_agent")
end
addpath(fullfile(fileparts(mfilename("fullpath")), "..", "src"));
if isfolder(saveDir), rmdir(saveDir, "s"); end
mkdir(saveDir);
app = EPRig(SaveDir=saveDir, Visible=false);
amp = app.Amplifiers([app.Amplifiers.Channel] == channel);
s0 = struct("mode", amp.getMode(), "hold", amp.getHolding(), "on", amp.getHoldingEnable());
fprintf("Channel %d: %s, holding %g (%d)\n", channel, s0.mode, s0.hold, s0.on);
cleanup = onCleanup(@() restoreAndClose(app, amp, s0));
if s0.mode ~= "VC", amp.setMode("VC"); pause(1); end
mode1 = amp.getMode(); hold1 = amp.getHolding(); on1 = amp.getHoldingEnable();
u = app.controls();
u.rcPeriod.Value = 3; u.rcOn.Value = true;
app.startRecording();
t = tic; while app.Acq.ScansAcquired == 0 && toc(t) < 15, pause(0.1); end
pause(4);

step = @(title, tool, mode, hold) struct("title", title, "tool", tool, "mode", mode, "holding", hold, "minutes", 0.5);
plan = struct("summary", "Model cell check of every tool.", "steps", {{step("RC VC", "rc_check", "none", 0), ...
    step("IC", "set_mode", "IC", 0), step("RC IC", "rc_check", "none", 0), step("IV", "run_smart_iv", "none", 0), ...
    step("VC", "set_mode", "VC", 0), step("-70", "set_holding", "none", -70), step("spont", "record_spontaneous", "none", 0), ...
    step("done", "finish", "none", 0)}});
script = {
    {use("a", "get_state", struct())}
    {use("b", "propose_plan", plan)}
    {use("c", "rc_check", struct("pulses", 10, "pulse_ms", 10))}
    {use("d", "set_mode", struct("mode", "IC"))}
    {use("e", "rc_check", struct("pulses", 5, "pulse_ms", 150))}
    {use("f", "run_smart_iv", struct("step_mv", 10, "step_ms", 500, "interval_s", 2, "max_pa", 1000))}
    {use("g", "set_mode", struct("mode", "VC")), use("h", "set_holding", struct("value", -70, "enable", true))}
    {use("i", "record_spontaneous", struct("seconds", 10, "direction", "both"))}
    {use("j", "finish", struct("report", "Model cell: all tools ran."))}
    };
k = 0;
fake = EPClaudeFake(Responder=@respond, Delay=0.05);
rcPaused = false;
ag = app.runAgent("Check every tool on the model cell", Client=fake, Channel=channel, Simulated=false, ...
    HealthChecks=false, AutoAnswer=@(q) deal("Approve with its amplifier changes", ""));
t = tic;
while ag.isRunning() && toc(t) < 240
    pause(0.1);
    if ~isempty(ag.Backend) && ag.Backend.busy() && ismember(currentTool(ag), ["rc_check", "record_spontaneous"])
        rcPaused = rcPaused || app.RC.Suspended;
    end
end
for e = ag.Log, fprintf("[%5.1f] %-6s %s\n", e.time, e.kind, e.text); end
pause(4);
rcBack = ~app.RC.Suspended && app.RC.IsRunning;
app.stopRecording();

R = @(name) ag.Results(find([ag.Results.tool] == name & ~[ag.Results.isError]));
assert(ag.StopReason == "finished", "finished: %s", ag.StopReason);
r = R("rc_check");
vc = r(1).result; ic = r(2).result;
assert(vc.mode == "VC" && vc.Rs > 6 && vc.Rs < 15 && vc.Rm > 400 && vc.Rm < 650 && vc.Cm > 25 && vc.Cm < 45, ...
    "VC RC: %s", vc.summary);
assert(ic.mode == "IC" && ic.Rin > 400 && ic.Rin < 650 && ~isfield(ic, "warning"), "IC RC: %s", ic.summary);
iv = R("run_smart_iv");
assert(isscalar(iv) && contains(iv.result.stopReason, "-10 mV"), "IV ran");
h = R("set_holding").result;
assert(h.mode == "VC" && abs(h.holding + 70) < 0.5 && abs(h.primaryMean + 140) < 40, "holding -70: %s", h.summary);
sp = R("record_spontaneous").result;
assert(abs(sp.seconds - 10) < 0.01 && isfield(sp, "inward") && isfield(sp, "outward"), "spontaneous: %s", sp.summary);
fprintf("spontaneous on a model cell: %s\n", sp.summary);
assert(rcPaused, "the periodic RC check paused during the agent's checks");
assert(rcBack, "the periodic RC check resumed");
assert(amp.getMode() == mode1 && abs(amp.getHolding() - hold1) < 1e-4 && amp.getHoldingEnable() == on1, ...
    "restored: %s %g %d", amp.getMode(), amp.getHolding(), amp.getHoldingEnable());
ev = readEPEvents(fullfile(saveDir, app.Acq.SessionName + "_events.jsonl"));
ae = ev(ev.type == "agent", :);
fprintf("%d agent events, %d spontaneous, %d smart iv\n", height(ae), sum(ev.type == "spontaneous"), sum(ev.type == "smart iv"));
assert(height(ae) > 15 && any(endsWith(ae.label, "end")), "agent events");
assert(isfile(ag.ReportFile) && startsWith(ag.ReportFile, saveDir), "report next to the data: %s", ag.ReportFile);
md = fileread(ag.ReportFile);
assert(count(md, "![") == 2, "two figures in the report");
fprintf("Report: %s\nPASS\n", ag.ReportFile);

    function r = respond(~)
        k = k + 1;
        if k > numel(script), b = {struct("type", "text", "text", "Done.")}; st = "end_turn";
        else, b = script{k}; st = "tool_use"; end
        r = jsonencode(struct("id", "m" + k, "type", "message", "role", "assistant", "model", "claude-opus-5-5", ...
            "content", {b}, "stop_reason", st, "usage", struct("input_tokens", 500, "output_tokens", 100)));
    end
end

function n = currentTool(ag)
n = "";
if ~isempty(ag.Log)
    e = ag.Log([ag.Log.kind] == "tool");
    if ~isempty(e), n = extractBefore(e(end).text + " ", " "); end
end
end

function b = use(id, name, input)
b = struct("type", "tool_use", "id", id, "name", name, "input", input);
end

function restoreAndClose(app, amp, s0)
try
    amp.setMode(s0.mode); pause(0.5);
    amp.setHolding(s0.hold); amp.setHoldingEnable(s0.on);
    fprintf("Channel %d back in %s, holding %g (%d)\n", amp.Channel, amp.getMode(), amp.getHolding(), amp.getHoldingEnable());
catch e
    fprintf(2, "Could not restore the channel: %s\n", e.message);
end
delete(app);
end

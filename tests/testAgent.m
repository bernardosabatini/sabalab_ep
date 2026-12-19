function testAgent()
%TESTAGENT The experiment agent's loop, limits, approvals and report, offline.
%
%   A scripted stand-in for Claude (EPClaudeFake) drives EPAgent against the
%   simulated cell (EPAgentSim): no network, no cost, no hardware. Checks
%   jsonSplit, event detection on simulated EPSCs, then whole runs: the plan
%   gate, pre-approved and unplanned amplifier changes, parallel tool calls,
%   the conversation sent back exactly (thinking signatures), system notes,
%   the IV and spontaneous-event tools, restoring the amplifier, the report
%   files; then a cell with high Rs (the health stop), a budget limit, a
%   refusal, and the user's Stop.
here = fileparts(mfilename("fullpath"));
addpath(fullfile(here, "..", "src"));
out = fullfile(tempdir, "sabalab_ep_testAgent");
if isfolder(out), rmdir(out, "s"); end
mkdir(out);
fails = 0;

%% jsonSplit keeps the exact text
[raw, keys] = jsonSplit('{"a": [1], "b":{"c":"x,}]\"y"}, "d" : -1.50e3}');
fails = fails + check("jsonSplit keys", isequal(keys, ["a" "b" "d"]), strjoin(keys));
fails = fails + check("jsonSplit raw", isequal(raw, {'[1]', '{"c":"x,}]\"y"}', '-1.50e3'}), strjoin(string(raw), " | "));
fails = fails + check("jsonSplit array", isequal(jsonSplit('[ {"x":[2]} , "y",3 ]'), {'{"x":[2]}', '"y"', '3'}), "");

%% event detection on simulated EPSCs
fs = 10000;
[y, tr] = simSynapticTrace(fs, 60, Seed=3);
ev = detectEvents(y, fs);
hit = arrayfun(@(i) any(abs(tr.index - i) < 15), ev.index);
big = tr.amplitude > 3 * ev.noise;
found = arrayfun(@(i) any(abs(ev.index - i) < 15), tr.index(big));
fails = fails + check("events: no false positives", mean(hit) > 0.97, sprintf("%d of %d match", nnz(hit), ev.n));
fails = fails + check("events: finds the clear ones", mean(found) > 0.9, sprintf("%.0f%% of events > 3x noise", 100 * mean(found)));
fails = fails + check("events: amplitude", abs(median(ev.amplitude) - median(tr.amplitude(big))) < 4, ...
    sprintf("%.1f vs %.1f pA", median(ev.amplitude), median(tr.amplitude(big))));
fails = fails + check("events: decay", abs(ev.averageDecay - 4) < 1.2, sprintf("%.2f ms", ev.averageDecay));
fails = fails + check("events: none in noise", detectEvents(2.5 * randn(600000, 1), fs).n <= 2, "");

%% a full run
script = fullRun();
asked = strings(0, 1);
[ag, fake] = runAgent(script, out, @auto);
fprintf("run 1: %s, %d tool calls, %d requests\n", ag.StopReason, ag.ToolCount, fake.Requests);
for e = ag.Log, fprintf("  [%5.1f s] %-7s %s\n", e.time, e.kind, extractBefore(e.text + string(blanks(150)), 150)); end
fails = fails + check("finished by Claude", ag.StopReason == "finished", ag.StopReason);
fails = fails + check("plan gate", any(contains([ag.Log.text], "Propose a plan with propose_plan first")), "");
fails = fails + check("only the unplanned change was asked", isequal(asked, "approval"), strjoin(asked, ","));
b = fake.Bodies;
fails = fails + check("every request is valid JSON", all(arrayfun(@(s) isstruct(jsondecode(s)), b)), "");
fails = fails + check("thinking returned exactly", all(contains(b(2:end), '"signature":"sig/AB+c=="')), "");
m = jsondecode(b(end)).messages;
roles = string(cellfun(@(x) x.role, num2cell_(m), UniformOutput=false));
fails = fails + check("system notes follow user turns", all(roles(find(roles == "system") - 1) == "user"), strjoin(roles, " "));
par = find(contains(b, '"name":"set_mode","input":{"mode":"VC"}'), 1);
lastUser = num2cell_(jsondecode(b(par)).messages);      % the first request after the two calls
nres = 0; c = lastUser{end}.content;
if lastUser{end}.role == "system", c = lastUser{end - 1}.content; end
if iscell(c), nres = numel(c); elseif isstruct(c), nres = numel(c); end
fails = fails + check("parallel calls answered together", nres == 2, sprintf("%d results", nres));
iv = ag.Results([ag.Results.tool] == "run_smart_iv").result;
fails = fails + check("IV ran", isfield(iv, "rheobasePA") && isfinite(iv.rheobasePA), iv.summary);
sp = ag.Results([ag.Results.tool] == "record_spontaneous");
fails = fails + check("sEPSCs found", sp(1).result.inward.count > 120, sp(1).result.summary);
fails = fails + check("sIPSCs found at 0 mV", sp(2).result.outward.count > 50, sp(2).result.summary);
rc = ag.Results([ag.Results.tool] == "rc_check" & ~[ag.Results.isError]);
short = rc(arrayfun(@(r) r.result.mode == "IC" && r.result.pulseMs == 20, rc));
fails = fails + check("short IC pulse flagged", isscalar(short) && isfield(short.result, "warning"), short(1).result.summary);
fails = fails + check("amplifier restored", ag.Backend.Mode == "VC" && ag.Backend.HoldVC == -70, ...
    sprintf("%s %g", ag.Backend.Mode, ag.Backend.HoldVC));
[d, n] = fileparts(ag.ReportFile);
fails = fails + check("report files", isfile(ag.ReportFile) && isfile(fullfile(d, n + ".html")) && isfile(fullfile(d, n + ".json")), ag.ReportFile);
md = fileread(ag.ReportFile);
fails = fails + check("report has Claude's text and figures", contains(md, "Rheobase") && count(md, "![") == 3, "");
fails = fails + check("cost counted", ag.cost() > 0, sprintf("$%.3f", ag.cost()));
fails = fails + check("events logged", numel(ag.Backend.Events) > 20 && ag.Backend.Events(end).label == "end", ...
    sprintf("%d", numel(ag.Backend.Events)));
copyfile(ag.ReportFile, fullfile(out, "report.md"));

%% a cell with high access resistance: the health check asks, the user stops
asked = strings(0, 1);
[ag, ~] = runAgent(fullRun(), out, @auto, Rs0=35);
fails = fails + check("health stop", startsWith(ag.StopReason, "stopped by the user: Cell health") && ...
    ismember("health", asked), ag.StopReason);
fails = fails + check("no IV after the health stop", ~any([ag.Results.tool] == "run_smart_iv"), "");

%% the budget
asked = strings(0, 1);
[ag, ~] = runAgent(fullRun(), out, @auto, MaxTools=3);
fails = fails + check("budget stops the run", contains(ag.StopReason, "budget") || ag.StopReason == "finished", ag.StopReason);
fails = fails + check("budget error returned", any(contains([ag.Log.text], "budget is used up")), "");

%% a refusal
[ag, ~] = runAgent({struct("blocks", {{txt("No.")}}, "stop", "refusal")}, out, @auto);
fails = fails + check("refusal ends the run", startsWith(ag.StopReason, "Claude declined"), ag.StopReason);

%% the user stops in the middle
[ag, ~] = runAgent(fullRun(), out, @auto, StopAfter=6);
fails = fails + check("user stop", ag.StopReason == "stopped by the user" && ag.Backend.Mode == "VC", ag.StopReason);
fails = fails + check("report after a stop", isfile(ag.ReportFile) && contains(fileread(ag.ReportFile), "None: the run ended"), "");

fprintf("\n%s: %d failure(s)\n", ifelse(fails == 0, "PASS", "FAIL"), fails);
if fails, error("testAgent:fail", "%d check(s) failed", fails); end

    function [c, m] = auto(q)
        asked(end+1) = q.kind;
        m = "";
        switch q.kind
            case "plan", c = "Approve with its amplifier changes"; asked(end) = [];
            case "approval", c = "Approve";
            case "health", c = "Stop";
            otherwise, c = q.choices(1);
        end
    end
end

function [ag, fake] = runAgent(script, out, auto, opts)
arguments
    script
    out
    auto
    opts.Rs0 = 12
    opts.MaxTools = 60
    opts.StopAfter = Inf
end
k = 0;
fake = EPClaudeFake(Responder=@respond, Delay=0.02);
sim = EPAgentSim(OutDir=out, Delay=0.02, Rs0=opts.Rs0, HealthChecks=false);
ag = EPAgent(Client=fake, Backend=sim, AutoAnswer=auto, MaxTools=opts.MaxTools, ...
    Context=struct("cell", "model neuron", "internal", "K-gluconate", "bath", "ACSF", "temperature", "32 C"));
ag.start("Characterize the active and passive properties of this cell and of its spontaneous inputs");
t0 = tic;
while ag.isRunning() && toc(t0) < 180
    pause(0.05);
    if fake.Requests >= opts.StopAfter, ag.stop(); end
end
if ag.isRunning(), ag.stop("test timeout"); end

    function r = respond(~)
        k = k + 1;
        if k > numel(script), s = struct("blocks", {{txt("Done.")}}, "stop", "end_turn");
        else, s = script{k}; end
        r = jsonencode(struct("id", "msg_" + k, "type", "message", "role", "assistant", "model", "claude-opus-5-5", ...
            "content", {s.blocks}, "stop_reason", s.stop, "usage", struct("input_tokens", 800, "output_tokens", 300, ...
            "cache_read_input_tokens", 6000, "cache_creation_input_tokens", 0)));
    end
end

function s = fullRun()
th = struct("type", "thinking", "thinking", "", "signature", "sig/AB+c==");
step = @(title, tool, mode, hold, mins) struct("title", title, "tool", tool, "mode", mode, "holding", hold, "minutes", mins);
plan = struct("summary", "Access and passive properties in VC, then IC properties and an IV, then sEPSCs at -70 mV and sIPSCs at 0 mV.", ...
    "steps", {{step("RC check in VC", "rc_check", "none", 0, 0.5), step("Switch to IC", "set_mode", "IC", 0, 0.1), ...
    step("Passive properties in IC", "rc_check", "none", 0, 0.5), step("Smart IV", "run_smart_iv", "none", 0, 2), ...
    step("Back to VC", "set_mode", "VC", 0, 0.1), step("Hold at -70 mV", "set_holding", "none", -70, 0.1), ...
    step("sEPSCs", "record_spontaneous", "none", 0, 1), step("Hold at 0 mV", "set_holding", "none", 0, 0.1), ...
    step("sIPSCs", "record_spontaneous", "none", 0, 1), step("Report", "finish", "none", 0, 0.5)}});
s = {
    struct("blocks", {{th, txt("Checking the rig first."), use("t1", "get_state", struct()), use("t0", "rc_check", struct("pulses", 10, "pulse_ms", 10))}}, "stop", "tool_use")
    struct("blocks", {{th, use("t2", "propose_plan", plan)}}, "stop", "tool_use")
    struct("blocks", {{th, use("t3", "rc_check", struct("pulses", 10, "pulse_ms", 10))}}, "stop", "tool_use")
    struct("blocks", {{use("t4", "set_mode", struct("mode", "IC"))}}, "stop", "tool_use")
    struct("blocks", {{use("t5", "rc_check", struct("pulses", 10, "pulse_ms", 20))}}, "stop", "tool_use")
    struct("blocks", {{txt("Rin is underestimated with 20 ms; repeating with 150 ms."), use("t6", "rc_check", struct("pulses", 5, "pulse_ms", 150))}}, "stop", "tool_use")
    struct("blocks", {{use("t7", "run_smart_iv", struct("step_mv", 10, "step_ms", 500, "interval_s", 3, "max_pa", 1000))}}, "stop", "tool_use")
    struct("blocks", {{use("t8", "set_mode", struct("mode", "VC")), use("t9", "set_holding", struct("value", -70, "enable", true))}}, "stop", "tool_use")
    struct("blocks", {{use("t10", "record_spontaneous", struct("seconds", 60, "direction", "inward"))}}, "stop", "tool_use")
    struct("blocks", {{use("t11", "set_holding", struct("value", 0, "enable", true))}}, "stop", "tool_use")
    struct("blocks", {{use("t12", "record_spontaneous", struct("seconds", 60, "direction", "outward"))}}, "stop", "tool_use")
    struct("blocks", {{use("t12b", "set_holding", struct("value", -60, "enable", true))}}, "stop", "tool_use")
    struct("blocks", {{use("t13", "finish", struct("report", "## Summary" + newline + "Rheobase and the rest come from the tool results."))}}, "stop", "tool_use")
    };
end

function b = txt(t)
b = struct("type", "text", "text", t);
end

function b = use(id, name, input)
b = struct("type", "tool_use", "id", id, "name", name, "input", input);
end

function c = num2cell_(m)
if iscell(m), c = m; else, c = num2cell(m); end
end

function f = check(name, ok, detail)
if ok, fprintf("  ok    %s  %s\n", name, detail); f = 0;
else, fprintf("  FAIL  %s  %s\n", name, detail); f = 1; end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

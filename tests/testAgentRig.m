function testAgentRig()
%TESTAGENTRIG The Agent tab end to end on a simulated cell (scripted Claude, no hardware or network).
%
%   Opens EPRig hidden, fills the Agent tab, runs a short scripted session on
%   the simulated cell with the window's own controls (plan Approve button,
%   log, status), and saves a screenshot of the tab to docs/agent_tab.png.
here = fileparts(mfilename("fullpath"));
addpath(fullfile(here, "..", "src"));
fails = 0;
app = EPRig(Visible=false, Amplifiers=MultiClamp700B.empty);
cleanup = onCleanup(@() delete(app));
u = app.controls();
u.saveDir.Value = tempdir; u.agentCell.Value = "model neuron"; u.agentInternal.Value = "K-gluconate"; u.agentSim.Value = true;
k = 0;
plan = struct("summary", "Passive properties, then an IV.", "steps", {{ ...
    struct("title", "Switch to IC", "tool", "set_mode", "mode", "IC", "holding", 0, "minutes", 0.1), ...
    struct("title", "Smart IV", "tool", "run_smart_iv", "mode", "none", "holding", 0, "minutes", 2), ...
    struct("title", "Report", "tool", "finish", "mode", "none", "holding", 0, "minutes", 0.5)}});
script = {
    {use("a", "propose_plan", plan)}
    {use("b", "set_mode", struct("mode", "IC"))}
    {use("c", "run_smart_iv", struct("step_mv", 10, "step_ms", 500, "interval_s", 3, "max_pa", 1000))}
    {use("d", "finish", struct("report", "## Summary" + newline + "| a | b |" + newline + "|---|---|" + newline + "| 1 | 2 |"))}
    };
fake = EPClaudeFake(Responder=@respond, Delay=0.02);
ag = app.runAgent(strjoin(string(u.agentGoal.Value), " "), Client=fake, Channel=1);
t0 = tic;
while isempty(ag.Question) && toc(t0) < 20, pause(0.05); end
fails = fails + check("plan shown", contains(strjoin(string(u.agentPlan.Value)), "Smart IV") && u.agentApproveAll.Enable == "on", "");
u.agentApproveAll.ButtonPushedFcn();          % the user approves with the amplifier changes
while ag.isRunning() && toc(t0) < 120, pause(0.05); end
fprintf("%s\n", strjoin(string(u.agentLog.Value), newline));
fails = fails + check("finished", ag.StopReason == "finished", ag.StopReason);
fails = fails + check("no extra approval asked", ~any([ag.Log.kind] == "ask" & contains([ag.Log.text], "wants to")), "");
fails = fails + check("status line", contains(u.agentStatus.Text, "Done"), u.agentStatus.Text);
fails = fails + check("report button", u.agentReport.Enable == "on" && isfile(ag.ReportFile), ag.ReportFile);
fails = fails + check("restored", ag.Backend.Mode == "VC", ag.Backend.Mode);
html = fileread(replace(ag.ReportFile, ".md", ".html"));
fails = fails + check("html table", contains(html, "<table>") && contains(html, "<img"), "");
u.tabs.SelectedTab = u.agentTab;
exportapp(app.Figure, fullfile(here, "..", "docs", "agent_tab.png"));
fprintf("\n%s: %d failure(s)\n", ifelse(fails == 0, "PASS", "FAIL"), fails);
if fails, error("testAgentRig:fail", "%d check(s) failed", fails); end

    function r = respond(~)
        k = k + 1;
        if k > numel(script), b = {struct("type", "text", "text", "Done.")}; st = "end_turn";
        else, b = script{k}; st = "tool_use"; end
        r = jsonencode(struct("id", "m" + k, "type", "message", "role", "assistant", "model", "claude-opus-5-5", ...
            "content", {b}, "stop_reason", st, "usage", struct("input_tokens", 500, "output_tokens", 100)));
    end
end

function b = use(id, name, input)
b = struct("type", "tool_use", "id", id, "name", name, "input", input);
end

function f = check(name, ok, detail)
if ok, fprintf("  ok    %s  %s\n", name, detail); f = 0;
else, fprintf("  FAIL  %s  %s\n", name, detail); f = 1; end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

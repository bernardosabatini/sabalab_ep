function mdFile = agentReport(ag, base)
%AGENTREPORT Write an experiment agent's report: <base>N.md, .html and .json.
%
%   file = agentReport(agent, "D:\data\cell1_0003_agent")   % -> ..._agent1.md, .html, .json
%
%   The Markdown and HTML hold the goal, context, Claude's report, a table
%   of every tool call with its result, the figures and the log. The JSON
%   holds everything, including the full conversation and every API
%   response: the audit trail.
if nargin < 2 || string(base) == ""
    base = fullfile(tempdir, "sabalab_ep_agent_" + string(datetime("now", "Format", "yyyyMMdd_HHmmss")) + "_agent");
end
base = string(base);
k = 1;
while isfile(base + k + ".md"), k = k + 1; end
stem = base + k;
[dir, ~] = fileparts(stem);

c = ag.Context;
L = strings(0, 1);
L(end+1) = "# Experiment agent report";
L(end+1) = "";
L(end+1) = "- **Goal:** " + ag.Goal;
L(end+1) = sprintf("- **Channel:** %d. **Date:** %s. **Duration:** %.1f min, %d tool calls, $%.2f (%s).", ...
    ag.Backend.Channel, string(datetime("now", "Format", "yyyy-MM-dd HH:mm")), ag.minutes(), ag.ToolCount, ag.cost(), ...
    string(ag.Client.Model));
L(end+1) = "- **Ended:** " + ag.StopReason;
L(end+1) = sprintf("- **Context:** cell %s; internal %s; bath %s; temperature %s.", orDash(c.cell), ...
    orDash(c.internal), orDash(c.bath), orDash(c.temperature));
L(end+1) = "";
L(end+1) = "## Claude's report";
L(end+1) = "";
if ag.Report ~= "", L(end+1) = ag.Report;
else, L(end+1) = "(None: the run ended before Claude wrote one. The measurements below are complete.)"; end
L(end+1) = "";
L(end+1) = "## Measurements";
L(end+1) = "";
L(end+1) = "| # | min | Tool | Arguments | Result |";
L(end+1) = "|---|---|---|---|---|";
for i = 1:numel(ag.Results)
    r = ag.Results(i);
    res = r.result;
    if isfield(res, "summary"), txt = string(res.summary);
    elseif isfield(res, "error"), txt = "Error: " + string(res.error);
    else, txt = string(jsonencode(res)); if strlength(txt) > 200, txt = extractBefore(txt, 200) + "..."; end
    end
    L(end+1) = sprintf("| %d | %.1f | %s | %s | %s |", i, r.time / 60, r.tool, cell_(jsonencode(r.input)), cell_(txt)); %#ok<AGROW>
end
figs = ag.Files(endsWith(ag.Files, ".png"));
if ~isempty(figs)
    L(end+1) = ""; L(end+1) = "## Figures"; L(end+1) = "";
    for f = figs(:)'
        [fd, fn, fe] = fileparts(f);
        rel = f; if strcmpi(fd, dir), rel = fn + fe; end
        L(end+1) = "![" + fn + "](" + strrep(rel, "\", "/") + ")"; %#ok<AGROW>
        L(end+1) = ""; %#ok<AGROW>
    end
end
L(end+1) = ""; L(end+1) = "## Log"; L(end+1) = "";
for e = ag.Log
    L(end+1) = sprintf("- [%02d:%02d] **%s:** %s", floor(e.time / 60), floor(mod(e.time, 60)), e.kind, ...
        strrep(e.text, newline, " ")); %#ok<AGROW>
end
md = strjoin(L, newline);
mdFile = stem + ".md";
writeText(mdFile, md);
writeText(stem + ".html", mdToHtml(md, "Experiment agent report"));
log = struct("goal", ag.Goal, "context", ag.Context, "channel", ag.Backend.Channel, "model", string(ag.Client.Model), ...
    "stopReason", ag.StopReason, "minutes", ag.minutes(), "toolCalls", ag.ToolCount, "cost", ag.cost(), ...
    "usage", ag.Client.Usage, "plan", ag.Plan, "report", ag.Report, "results", ag.Results, "log", ag.Log, ...
    "files", ag.Files, "messages", ag.Messages, "responses", ag.Responses);
writeText(stem + ".json", jsonencode(log, PrettyPrint=true));
end

function s = orDash(v)
s = string(v); if strtrim(s) == "", s = "-"; end
end

function s = cell_(t)
s = strrep(strrep(string(t), "|", "/"), newline, " ");
end

function writeText(file, txt)
fid = fopen(file, "w", "n", "UTF-8");
if fid < 0, error("agentReport:write", "Cannot write %s", file); end
fprintf(fid, "%s", txt);
fclose(fid);
end

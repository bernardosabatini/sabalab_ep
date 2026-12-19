classdef EPAgent < handle
    %EPAGENT Claude plans and runs experiments on the rig from a goal in plain English.
    %
    %   ag = EPAgent(Client=EPClaudeClient(), Backend=EPAgentRig(rig, 2));
    %   ag.Context = struct("cell", "CA1 pyramidal, acute slice", "internal", "K-gluconate", ...
    %       "bath", "ACSF", "temperature", "32 C");
    %   ag.start("Characterize the active and passive properties of this cell and its spontaneous inputs");
    %   ... ag.Question (the plan, approvals): ag.answer("Approve")
    %   ag.pause(); ag.resume(); ag.stop();
    %
    %   A manual tool-use loop on the Claude Messages API. Claude gets the
    %   goal, the context and the rig's state, proposes a plan (the user
    %   approves it), then calls the rig's tools one at a time (agentTools.json).
    %   MATLAB checks every call against hard limits, asks the user before
    %   amplifier changes (unless pre-approved with the plan), checks the
    %   cell's health, runs the tool through the Backend (EPAgentRig on the
    %   rig, EPAgentSim for a simulated cell) and returns a short JSON result.
    %   Nothing blocks: the API calls and the tools run from timers, so the
    %   recording goes on. At the end the starting mode and holding are
    %   restored and the report is saved (agentReport): <recording>_agentN
    %   .md, .html and .json next to the data.
    %
    %   Questions for the user (Question: kind "plan", "approval", "health"
    %   or "question", text, choices) wait for answer(choice, comment).
    %   AutoAnswer = f(question) -> [choice, comment] answers them in tests.
    %   UpdateFcn(agent) runs after every change, for the window.

    properties
        Client = []                        % EPClaudeClient or EPClaudeFake
        Backend = []                       % EPAgentRig or EPAgentSim
        Context = struct("cell", "", "internal", "", "bath", "", "temperature", "")
        MaxMinutes (1,1) double = 30
        MaxTools (1,1) double = 60
        MaxDollars (1,1) double = 5
        HealthChecks (1,1) logical = true
        PlanEffort (1,1) string = "high"
        StepEffort (1,1) string = "medium"
        MaxTokens (1,1) double = 16000
        AutoAnswer = []
        UpdateFcn = []
    end

    properties (SetAccess = private)
        Goal (1,1) string = ""
        State (1,1) string = "idle"        % idle | thinking | tool | asking | done
        Paused (1,1) logical = false
        Question = []                      % struct(kind, text, choices) awaiting answer()
        Plan = []
        PlanApproved (1,1) logical = false
        Approved = struct("tool", {}, "mode", {}, "holding", {}, "used", {})
        Log = struct("time", {}, "kind", {}, "text", {})
        Results = struct("time", {}, "tool", {}, "input", {}, "result", {}, "isError", {})
        Files = strings(0, 1)
        ToolCount (1,1) double = 0
        Report (1,1) string = ""
        StopReason (1,1) string = ""
        ReportFile (1,1) string = ""
        Messages = strings(0, 1)           % the conversation, raw JSON, as sent
        Responses = strings(0, 1)          % every API response, raw
        Snapshot = []                      % amplifier state at the start
    end

    properties (Access = private)
        Timer = []
        T0 = []
        ToolsJson = ''
        System = ''
        Queue = struct("id", {}, "name", {}, "input", {})
        Outbox = {}
        Notes = strings(0, 1)
        Current = []
        Nudges (1,1) double = 0
        Over (1,1) double = 0
        Warned (1,1) logical = false
        Retry (1,1) logical = false
        Baseline = struct("Rs", NaN)
        Acked = strings(0, 1)
        Continue_ = []
    end

    methods
        function obj = EPAgent(opts)
            arguments
                opts.?EPAgent
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function start(obj, goal)
            if obj.State ~= "idle", error("EPAgent:running", "The agent has already run; make a new one."); end
            goal = strtrim(string(goal));
            if goal == "", error("EPAgent:goal", "Say what to do."); end
            obj.Goal = goal;
            here = fileparts(mfilename("fullpath"));
            obj.ToolsJson = strtrim(fileread(fullfile(here, "agentTools.json")));
            jsondecode(obj.ToolsJson);                          % fail early if it is broken
            obj.System = fileread(fullfile(here, "agentSystemPrompt.md"));
            obj.T0 = tic;
            obj.Snapshot = obj.Backend.snapshot();
            obj.Backend.logEvent("start", struct("goal", goal, "context", obj.Context));
            c = obj.Context;
            txt = sprintf(['Context of the preparation:\n- Cell / preparation: %s\n- Internal solution: %s\n' ...
                '- Bath and drugs: %s\n- Temperature: %s\n\nThe agent''s channel: %d.\n\nGoal: %s\n\n' ...
                'Current rig state:\n%s'], orNone(c.cell), orNone(c.internal), orNone(c.bath), ...
                orNone(c.temperature), obj.Backend.Channel, goal, jsonencode(obj.state()));
            obj.Messages(end+1) = jsonencode(struct("role", "user", "content", txt));
            obj.say("goal", goal);
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.1, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.tick(), ErrorFcn=@(~, e) obj.say("error", "timer: " + e.Data.message), ...
                Name="EPAgent");
            start(obj.Timer);
            obj.request();
        end

        function answer(obj, choice, comment)
            %ANSWER Reply to the pending Question with one of its choices.
            if nargin < 3, comment = ""; end
            if isempty(obj.Question), return; end
            q = obj.Question; f = obj.Continue_;
            obj.Question = []; obj.Continue_ = []; obj.State = "tool";
            txt = "Answer: " + choice; if strtrim(string(comment)) ~= "", txt = txt + " (" + comment + ")"; end
            obj.say("user", txt);
            obj.Backend.logEvent("answer", struct("kind", q.kind, "question", q.text, "answer", string(choice), ...
                "comment", string(comment)));
            f(string(choice), string(comment));
        end

        function pause(obj)
            %PAUSE Start nothing new (the running step finishes).
            if obj.State == "done" || obj.Paused, return; end
            obj.Paused = true; obj.say("user", "Paused"); obj.notify_();
        end

        function resume(obj)
            if ~obj.Paused || obj.State == "done", return; end
            obj.Paused = false; obj.say("user", "Resumed");
            if obj.Retry, obj.Retry = false; obj.request(); end
            obj.notify_();
        end

        function stop(obj, reason)
            %STOP End now: the running step is cancelled, the amplifier restored, a report written.
            if nargin < 2, reason = "stopped by the user"; end
            if obj.State == "done" || obj.State == "idle", return; end
            try, obj.Client.cancel(); catch, end
            try, obj.Backend.cancel(); catch, end
            obj.Current = []; obj.Question = []; obj.Continue_ = [];
            obj.finish(reason);
        end

        function tf = isRunning(obj)
            tf = obj.State ~= "idle" && obj.State ~= "done";
        end

        function m = minutes(obj)
            m = 0; if ~isempty(obj.T0), m = toc(obj.T0) / 60; end
        end

        function c = cost(obj)
            c = 0; if ~isempty(obj.Client), c = obj.Client.Cost; end
        end

        function s = status(obj)
            %STATUS One line: state, time, tools, cost.
            st = obj.State;
            if obj.Paused && st ~= "done", st = "paused"; end
            switch st
                case "thinking", st = "Claude is thinking";
                case "tool", if ~isempty(obj.Current), st = "running " + obj.Current.name; end
                case "asking", st = "waiting for your answer";
            end
            s = sprintf("%s: %.1f of %g min, %d of %d tool calls, $%.2f of $%g", st, obj.minutes(), ...
                obj.MaxMinutes, obj.ToolCount, obj.MaxTools, obj.cost(), obj.MaxDollars);
            if obj.State == "done", s = "Done (" + obj.StopReason + "): " + extractAfter(s, ": "); end
        end

        function delete(obj)
            obj.killTimer();
        end
    end

    methods (Access = private)
        %% the conversation
        function request(obj)
            if obj.State == "done", return; end
            obj.State = "thinking";
            effort = obj.StepEffort; if ~obj.PlanApproved, effort = obj.PlanEffort; end
            body = ['{"model":' jsonencode(char(obj.Client.Model)) ',"max_tokens":' num2str(obj.MaxTokens) ...
                ',"thinking":{"type":"adaptive"},"output_config":{"effort":"' char(effort) '"}' ...
                ',"cache_control":{"type":"ephemeral"}' ...
                ',"system":[{"type":"text","text":' jsonencode(obj.System) ',"cache_control":{"type":"ephemeral"}}]' ...
                ',"tools":' obj.ToolsJson ',"messages":[' char(strjoin(obj.Messages, ",")) ']}'];
            try
                obj.Client.send(body, @(ok, txt, info) obj.onResponse(ok, txt, info));
            catch e
                obj.say("error", "Claude API: " + e.message);
                obj.finish("error: " + e.message);
                return
            end
            obj.notify_();
        end

        function onResponse(obj, ok, txt, info)
            if ~isvalid(obj) || obj.State == "done", return; end
            if ~ok
                msg = "no answer"; if isfield(info, "message"), msg = info.message; end
                obj.say("error", "Claude API: " + msg + ". Press Resume to try again.");
                obj.Retry = true; obj.Paused = true; obj.State = "tool";
                obj.notify_(); return
            end
            obj.Responses(end+1) = string(txt);
            try
                resp = jsondecode(txt);
                [raw, keys] = jsonSplit(txt);
                craw = raw{keys == "content"};
                blocks = jsonSplit(craw);
            catch e
                obj.finish("error: unreadable response: " + e.message); return
            end
            obj.Messages(end+1) = string(['{"role":"assistant","content":' craw '}']);
            for k = 1:numel(blocks)
                b = jsondecode(blocks{k});
                switch b.type
                    case "text"
                        if strtrim(string(b.text)) ~= "", obj.say("claude", string(b.text)); end
                    case "tool_use"
                        in = b.input; if isempty(in) || ~isstruct(in), in = struct(); end
                        obj.Queue(end+1) = struct("id", string(b.id), "name", string(b.name), "input", in);
                end
            end
            stop = string(resp.stop_reason);
            if stop == "refusal"
                cat = "";
                try, cat = " (" + string(resp.stop_details.category) + ")"; catch, end
                obj.finish("Claude declined the request" + cat); return
            end
            if ~isempty(obj.Queue), obj.State = "tool"; obj.notify_(); return; end
            if stop == "max_tokens"
                obj.userText("Your reply was cut off by the length limit. Continue, more briefly.");
                obj.request(); return
            end
            obj.Nudges = obj.Nudges + 1;
            if obj.Nudges > 2, obj.finish("Claude stopped without a report"); return; end
            obj.userText("(Automatic message from the rig.) The run is still in progress and the user does not " + ...
                "read replies here. Continue with tool calls: ask_user to ask the user something, finish to end " + ...
                "with your report.");
            obj.request();
        end

        function userText(obj, txt)
            obj.Messages(end+1) = jsonencode(struct("role", "user", "content", string(txt)));
        end

        function sendResults(obj)
            obj.Messages(end+1) = string(['{"role":"user","content":[' strjoin(obj.Outbox, ",") ']}']);
            obj.Outbox = {};
            obj.budgetNote();
            if ~isempty(obj.Notes)
                obj.Messages(end+1) = jsonencode(struct("role", "system", "content", strjoin(obj.Notes, newline)));
                obj.Notes = strings(0, 1);
            end
            obj.request();
        end

        function tick(obj)
            if ~isvalid(obj) || obj.State == "done" || obj.State == "idle", return; end
            if ~obj.Backend.isAlive(), obj.stop("the recording stopped"); return; end
            if obj.minutes() > obj.MaxMinutes + 5, obj.stop("time limit"); return; end
            if obj.State ~= "tool" || obj.Paused || ~isempty(obj.Current) || ~isempty(obj.Question), return; end
            if ~isempty(obj.Queue)
                t = obj.Queue(1); obj.Queue(1) = [];
                try
                    obj.runTool(t);
                catch e
                    obj.refuse(t, "The rig could not run this: " + e.message);
                end
            elseif ~isempty(obj.Outbox)
                obj.sendResults();
            end
        end

        %% tools
        function runTool(obj, t)
            name = t.name; in = t.input;
            obj.say("tool", name + argsText(in));
            early = ["get_state", "propose_plan", "ask_user", "add_note", "finish"];
            if ~obj.PlanApproved && ~ismember(name, early)
                obj.refuse(t, "Propose a plan with propose_plan first: nothing that stimulates " + ...
                    "the cell or changes the amplifier runs until the user approves it."); return
            end
            if ~ismember(name, ["finish", "get_state", "ask_user"]) && obj.overBudget()
                obj.Over = obj.Over + 1;
                if obj.Over > 3, obj.stop("the budget is used up"); return; end
                obj.refuse(t, "The run's budget is used up (" + obj.budgetText() + ...
                    "). Call finish now with your report."); return
            end
            switch name
                case "get_state"
                    obj.reply(t, obj.state(), false);
                case "propose_plan"
                    obj.Plan = in;
                    obj.ask("plan", planText(in), ["Approve", "Approve with its amplifier changes", "Revise", "Stop"], ...
                        @(c, m) obj.planAnswer(t, c, m));
                case "ask_user"
                    ch = string(in.choices); if isempty(ch), ch = ["Yes", "No"]; end
                    ch = ch(1:min(4, end));
                    obj.ask("question", string(in.question), ch(:)', ...
                        @(c, m) obj.reply(t, struct("answer", c, "comment", m), false));
                case "finish"
                    obj.Report = string(in.report);
                    obj.reply(t, struct("ok", true), false);
                    obj.finish("finished");
                case {"set_mode", "set_holding"}
                    err = obj.limits(name, in);
                    if err ~= "", obj.refuse(t, err); return; end
                    if obj.preapproved(name, in)
                        obj.say("rig", "Pre-approved with the plan.");
                        obj.exec(t); return
                    end
                    obj.ask("approval", "Claude wants to " + changeText(name, in, obj.Backend.state().mode) + ...
                        " on channel " + obj.Backend.Channel + ".", ["Approve", "Refuse"], ...
                        @(c, m) obj.approvalAnswer(t, c, m));
                otherwise
                    err = obj.limits(name, in);
                    if err ~= "", obj.refuse(t, err); return; end
                    if ismember(name, ["rc_check", "run_smart_iv", "record_spontaneous", "run_protocol"])
                        h = obj.Backend.health();
                        if ~isempty(h) && obj.checkHealth(h, "the latest RC check")
                            obj.Queue = [t, obj.Queue];          % run it after the user answers
                            return
                        end
                    end
                    obj.exec(t);
            end
        end

        function exec(obj, t)
            obj.Current = t;
            obj.Backend.logEvent("tool " + t.name, t.input);
            obj.notify_();
            obj.Backend.start(t.name, t.input, @(res, files) obj.toolDone(t, res, files));
        end

        function toolDone(obj, t, res, files)
            if ~isvalid(obj) || obj.State == "done", return; end
            if isempty(obj.Current) || obj.Current.id ~= t.id, return; end
            obj.Current = [];
            obj.ToolCount = obj.ToolCount + 1;
            if nargin < 4, files = strings(0, 1); end
            obj.Files = [obj.Files; string(files(:))];
            isErr = isfield(res, "error");
            obj.Backend.logEvent("tool " + t.name + " done", res);
            if isErr, obj.say("error", t.name + ": " + string(res.error));
            elseif isfield(res, "summary"), obj.say("result", string(res.summary));
            end
            obj.reply(t, res, isErr);
            if ~isErr
                m = healthOf(t.name, res);
                if ~isempty(m), obj.checkHealth(m, t.name); end
            end
        end

        function reply(obj, t, res, isErr)
            r = res;
            if ~(obj.State == "done")
                obj.Results(end+1) = struct("time", obj.minutes() * 60, "tool", t.name, "input", t.input, ...
                    "result", r, "isError", isErr);
            end
            obj.Outbox{end+1} = char(jsonencode(struct("type", "tool_result", "tool_use_id", t.id, ...
                "content", string(jsonencode(res)), "is_error", logical(isErr))));
            obj.notify_();
        end

        function refuse(obj, t, msg)
            obj.say("error", t.name + ": " + msg);
            obj.reply(t, struct("error", msg), true);
        end

        function ask(obj, kind, text, choices, cont)
            obj.Question = struct("kind", kind, "text", string(text), "choices", string(choices));
            obj.Continue_ = cont;
            obj.State = "asking";
            obj.say("ask", string(text));
            obj.Backend.logEvent("ask", struct("kind", kind, "text", string(text)));
            obj.notify_();
            if ~isempty(obj.AutoAnswer)
                [c, m] = obj.AutoAnswer(obj.Question);
                if string(c) ~= "", obj.answer(c, m); end
            end
        end

        function planAnswer(obj, t, c, m)
            switch c
                case {"Approve", "Approve with its amplifier changes"}
                    obj.PlanApproved = true;
                    obj.Approved = obj.Approved([]);
                    if c ~= "Approve"
                        for s = obj.Plan.steps(:)'
                            if s.tool == "set_mode" && s.mode ~= "none"
                                obj.Approved(end+1) = struct("tool", "set_mode", "mode", string(s.mode), "holding", NaN, "used", false);
                            elseif s.tool == "set_holding"
                                obj.Approved(end+1) = struct("tool", "set_holding", "mode", "", "holding", s.holding, "used", false);
                            end
                        end
                    end
                    obj.reply(t, struct("approved", true, "preapprovedAmplifierChanges", numel(obj.Approved), ...
                        "comment", m), false);
                case "Revise"
                    obj.reply(t, struct("approved", false, "revise", m), false);
                otherwise
                    obj.reply(t, struct("approved", false, "stop", true), false);
                    obj.stop("stopped by the user at the plan");
            end
        end

        function approvalAnswer(obj, t, c, m)
            if c == "Approve", obj.exec(t);
            else, obj.refuse(t, "The user refused this change. " + m);
            end
        end

        function tf = preapproved(obj, name, in)
            tf = false;
            k = find(~[obj.Approved.used], 1);
            if isempty(k), return; end
            a = obj.Approved(k);
            if a.tool ~= name, return; end
            if name == "set_mode", tf = a.mode == string(in.mode);
            else, tf = abs(a.holding - in.value) <= 1 && in.enable;
            end
            if tf, obj.Approved(k).used = true; end
        end

        function err = limits(obj, name, in)
            err = "";
            bad = @(v, lo, hi) ~isnumeric(v) || ~isscalar(v) || ~isfinite(v) || v < lo || v > hi;
            switch name
                case "rc_check"
                    if bad(in.pulses, 5, 50) || in.pulses ~= round(in.pulses), err = "pulses must be 5-50"; end
                    if bad(in.pulse_ms, 10, 200), err = "pulse_ms must be 10-200"; end
                case "set_holding"
                    mode = obj.Backend.state().mode;
                    if mode == "VC" && bad(in.value, -100, 20), err = "in VC the holding must be -100 to +20 mV"; end
                    if mode == "IC" && bad(in.value, -300, 300), err = "in IC the holding must be -300 to +300 pA"; end
                    if ~ismember(mode, ["VC", "IC"]), err = "the amplifier is in " + mode + ": switch to VC or IC first"; end
                case "run_smart_iv"
                    if bad(in.step_mv, 2, 50), err = "step_mv must be 2-50"; end
                    if bad(in.step_ms, 100, 2000), err = "step_ms must be 100-2000"; end
                    if bad(in.interval_s, 1, 10), err = "interval_s must be 1-10"; end
                    if bad(in.max_pa, 50, 1500), err = "max_pa must be 50-1500"; end
                case "record_spontaneous"
                    if bad(in.seconds, 10, 600), err = "seconds must be 10-600"; end
                case "wait"
                    if bad(in.seconds, 1, 300), err = "seconds must be 1-300"; end
            end
            if err ~= "", err = "Outside the rig's limits: " + err + "."; end
        end

        %% health
        function asked = checkHealth(obj, m, source)
            % compare a measurement with the limits; true if the user is now being asked
            asked = false;
            if ~obj.HealthChecks, return; end
            issues = strings(0, 1); keys = strings(0, 1);
            if isfield(m, "Rt") && isfinite(m.Rt) && (m.Rt > 5000 || m.Rt < 20)
                obj.Notes(end+1) = sprintf("Health (%s): Rt %.0f MOhm: no cell. The run stops.", source, m.Rt);
                obj.stop(sprintf("no cell (Rt %.0f MOhm)", m.Rt)); asked = true; return
            end
            mode = ""; if isfield(m, "mode"), mode = string(m.mode); end
            if mode == "VC" && isfield(m, "Rs") && isfinite(m.Rs)
                if isnan(obj.Baseline.Rs), obj.Baseline.Rs = m.Rs; end
                if m.Rs > 30 || m.Rs > 1.5 * obj.Baseline.Rs
                    issues(end+1) = sprintf("Rs is %.1f MOhm (%.1f at the start)", m.Rs, obj.Baseline.Rs); keys(end+1) = "Rs";
                end
            end
            if mode == "VC" && isfield(m, "Ihold") && isfield(m, "holding") && isfinite(m.Ihold) ...
                    && ~isempty(m.holding) && m.holding <= -60 && m.Ihold < -300
                issues(end+1) = sprintf("the holding current is %.0f pA at %g mV", m.Ihold, m.holding); keys(end+1) = "Ihold";
            end
            if mode == "IC" && isfield(m, "Vrest") && isfinite(m.Vrest) && m.Vrest > -40
                issues(end+1) = sprintf("the resting potential is %.0f mV", m.Vrest); keys(end+1) = "Vrest";
            end
            new = ~ismember(keys, obj.Acked);
            if ~any(new), return; end
            obj.Acked = [obj.Acked; keys(new)];
            txt = "Cell health (" + source + "): " + strjoin(issues(new), "; ") + ".";
            obj.Notes(end+1) = txt + " The rig paused and asked the user.";
            obj.ask("health", txt + " Continue with this cell?", ["Continue", "Stop"], @(c, ~) obj.healthAnswer(c, txt));
            asked = true;
        end

        function healthAnswer(obj, c, txt)
            if c == "Continue"
                obj.Notes(end+1) = "The user chose to continue despite: " + txt;
            else
                obj.stop("stopped by the user: " + txt);
            end
        end

        %% budget
        function tf = overBudget(obj)
            tf = obj.minutes() >= obj.MaxMinutes || obj.ToolCount >= obj.MaxTools || obj.cost() >= obj.MaxDollars;
        end

        function budgetNote(obj)
            if obj.Warned, return; end
            f = max([obj.minutes() / obj.MaxMinutes, obj.ToolCount / obj.MaxTools, obj.cost() / obj.MaxDollars]);
            if f >= 0.8
                obj.Warned = true;
                obj.Notes(end+1) = "Budget: " + obj.budgetText() + ". Wrap up: finish within the next few steps.";
            end
        end

        function t = budgetText(obj)
            t = sprintf("%.1f of %g min, %d of %d tool calls, $%.2f of $%g", obj.minutes(), obj.MaxMinutes, ...
                obj.ToolCount, obj.MaxTools, obj.cost(), obj.MaxDollars);
        end

        function s = state(obj)
            s = obj.Backend.state();
            s.budget = obj.budgetText();
            left = obj.Approved(~[obj.Approved.used]);
            s.preapprovedChanges = strings(0, 1);
            for a = left
                if a.tool == "set_mode", s.preapprovedChanges(end+1) = "set_mode " + a.mode;
                else, s.preapprovedChanges(end+1) = "set_holding " + a.holding; end
            end
        end

        %% the end
        function finish(obj, reason)
            if obj.State == "done", return; end
            obj.StopReason = reason;
            obj.State = "done";
            obj.killTimer();
            try
                r = obj.Backend.restore(obj.Snapshot);
                if r ~= "", obj.say("rig", r); end
            catch e
                obj.say("error", "Restoring the amplifier: " + e.message);
            end
            obj.say("end", reason);
            try, obj.Backend.logEvent("end", struct("reason", reason, "minutes", obj.minutes(), ...
                    "tools", obj.ToolCount, "cost", obj.cost())); catch, end
            try
                obj.ReportFile = agentReport(obj, obj.Backend.outBase());
            catch e
                obj.say("error", "Writing the report: " + e.message);
            end
            obj.notify_();
        end

        function say(obj, kind, text)
            obj.Log(end+1) = struct("time", obj.minutes() * 60, "kind", string(kind), "text", string(text));
            obj.notify_();
        end

        function notify_(obj)
            if ~isempty(obj.UpdateFcn)
                try, obj.UpdateFcn(obj); catch, end
            end
        end

        function killTimer(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = [];
        end
    end
end

function s = orNone(v)
s = string(v); if strtrim(s) == "", s = "(not given)"; end
end

function t = argsText(in)
t = "";
f = string(fieldnames(in))';
if isempty(f), return; end
p = strings(0);
for k = f
    v = in.(k);
    if isnumeric(v) || islogical(v), p(end+1) = k + "=" + mat2str(v); %#ok<AGROW>
    elseif (isstring(v) || ischar(v)) && strlength(string(v)) < 60 && ~contains(string(v), newline)
        p(end+1) = k + "=" + string(v); %#ok<AGROW>
    end
end
if ~isempty(p), t = " (" + strjoin(p, ", ") + ")"; end
end

function t = planText(p)
t = string(p.summary) + newline;
total = 0;
for k = 1:numel(p.steps)
    s = p.steps(k);
    t = t + sprintf("%d. %s  [%s, %g min]\n", k, s.title, s.tool, s.minutes);
    total = total + s.minutes;
end
t = t + sprintf("About %g min in all.", total);
end

function t = changeText(name, in, mode)
if name == "set_mode"
    t = "switch to " + ifelse(in.mode == "VC", "voltage clamp", "current clamp");
else
    u = ifelse(mode == "VC", "mV", "pA");
    if in.enable, t = sprintf("set the holding to %g %s", in.value, u);
    else, t = "turn the holding off"; end
end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function m = healthOf(name, res)
% the health measures in a tool result
m = [];
switch name
    case "rc_check"
        m = res;
    case "run_smart_iv"
        if isfield(res, "cell") && isfield(res.cell, "Vrest"), m = struct("mode", "IC", "Vrest", res.cell.Vrest); end
    case "set_holding"
        if isfield(res, "mode") && res.mode == "VC" && isfield(res, "primaryMean")
            m = struct("mode", "VC", "Ihold", res.primaryMean, "holding", res.holding);
        end
end
end

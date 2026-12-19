classdef EPClaudeClient < handle
    %EPCLAUDECLIENT Non-blocking calls to the Claude Messages API from MATLAB.
    %
    %   c = EPClaudeClient();
    %   c.send(bodyJson, @(ok, text, info) ...)   % returns at once
    %
    %   bodyJson is the request body as JSON text (model, messages, tools, ...).
    %   The call runs on .NET's HttpClient (SendAsync) and a timer checks for
    %   the answer every 0.1 s, so MATLAB, and the recording's data callbacks,
    %   keep running while Claude thinks. When it is done the callback gets
    %   ok, the response text (JSON) and info: status, attempts, usage, cost
    %   (US$), seconds.
    %
    %   Retries: 429, 5xx and 529 (overloaded), and network errors, up to
    %   MaxRetries times with backoff (2, 4, 8 s). Refusals: with Fallbacks on,
    %   the server retries a refused request on another model
    %   (server-side-fallback beta, fallbacks: "default").
    %
    %   The API key is never stored in the repo or the settings. It comes from
    %   the ANTHROPIC_API_KEY environment variable, else MATLAB's secret store
    %   (getSecret("anthropic"), R2024a and later), else a Console sign-in made
    %   with "ant auth login" (a short-lived token from ant).

    properties
        Model (1,1) string = "claude-opus-5-5"
        Endpoint (1,1) string = "https://api.anthropic.com/v1/messages"
        Fallbacks (1,1) logical = true
        TimeoutSeconds (1,1) double = 600
        MaxRetries (1,1) double = 3
    end

    properties (SetAccess = private)
        Busy (1,1) logical = false
        Requests (1,1) double = 0
        Cost (1,1) double = 0              % US$, all requests so far
        Usage = struct("input", 0, "output", 0, "cacheRead", 0, "cacheWrite", 0)
        LastError (1,1) string = ""
    end

    properties (Access = private)
        Http = []
        Timer = []
        Task = []
        ReadTask = []
        Response = []
        Cancel = []
        Body = ''
        Fcn = []
        Attempt (1,1) double = 0
        T0 = []
        RetryAt (1,1) double = NaN
        Auth = struct("kind", "", "value", "")
    end

    methods
        function obj = EPClaudeClient(opts)
            arguments
                opts.?EPClaudeClient
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function send(obj, body, fcn)
            %SEND Post a request; fcn(ok, text, info) runs when it is done.
            if obj.Busy, error("EPClaudeClient:busy", "A request is already running."); end
            if obj.Auth.kind == ""
                [obj.Auth.value, obj.Auth.kind] = EPClaudeClient.credentials();
                if obj.Auth.kind == ""
                    error("EPClaudeClient:key", "No API key: set ANTHROPIC_API_KEY, or setSecret(""anthropic""), or run ""ant auth login"".");
                end
            end
            if isempty(obj.Http)
                try, NET.addAssembly("System.Net.Http"); catch, end
                obj.Http = System.Net.Http.HttpClient();
                obj.Http.Timeout = System.TimeSpan.FromSeconds(obj.TimeoutSeconds);
            end
            obj.Body = char(body); obj.Fcn = fcn; obj.Attempt = 0; obj.T0 = tic;
            obj.Busy = true; obj.LastError = "";
            obj.post();
            obj.Timer = timer(ExecutionMode="fixedSpacing", Period=0.1, BusyMode="drop", ...
                TimerFcn=@(~, ~) obj.poll(), Name="EPClaudeClient");
            start(obj.Timer);
        end

        function cancel(obj)
            %CANCEL Abandon the running request (its callback is not called).
            if ~isempty(obj.Cancel), try, obj.Cancel.Cancel(); catch, end, end
            obj.cleanup();
        end

        function delete(obj)
            obj.cancel();
            if ~isempty(obj.Http), try, obj.Http.Dispose(); catch, end, end
        end
    end

    methods (Static)
        function [value, kind] = credentials()
            %CREDENTIALS The API key (kind "key") or a Console sign-in token (kind "token").
            value = string(getenv("ANTHROPIC_API_KEY")); kind = "";
            if value ~= "", kind = "key"; return; end
            try
                value = string(getSecret("anthropic"));
                if value ~= "", kind = "key"; return; end
            catch
            end
            try
                [st, out] = system("ant auth print-credentials --access-token");
                out = strtrim(string(out));
                if st == 0 && out ~= "" && ~contains(out, " "), value = out; kind = "token"; return; end
            catch
            end
            value = "";
        end

        function [cost, u] = price(resp)
            %PRICE US$ for one response struct (jsondecode'd), from its usage and model.
            u = struct("input", 0, "output", 0, "cacheRead", 0, "cacheWrite", 0);
            if ~isfield(resp, "usage"), cost = 0; return; end
            us = resp.usage;
            g = @(f) getOr(us, f);
            u.input = g("input_tokens"); u.output = g("output_tokens");
            u.cacheRead = g("cache_read_input_tokens"); u.cacheWrite = g("cache_creation_input_tokens");
            m = ""; if isfield(resp, "model"), m = string(resp.model); end
            % US$ per million tokens: input, output, cache read, cache write (5 min)
            if startsWith(m, "claude-opus-5-5"), p = [4 20 0.2 5];
            elseif startsWith(m, "claude-sonnet-5-5"), p = [2 10 0.1 2.5];
            elseif startsWith(m, "claude-fable"), p = [8 40 0.2 10];
            elseif startsWith(m, "claude-opus"), p = [5 25 0.5 6.25];
            elseif startsWith(m, "claude-sonnet"), p = [2 10 0.2 2.5];
            else, p = [4 20 0.2 5];
            end
            cost = (u.input * p(1) + u.output * p(2) + u.cacheRead * p(3) + u.cacheWrite * p(4)) / 1e6;
        end
    end

    methods (Access = private)
        function post(obj)
            obj.Attempt = obj.Attempt + 1;
            obj.Requests = obj.Requests + 1;
            body = obj.Body;
            req = System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Post, char(obj.Endpoint));
            if obj.Auth.kind == "token"
                req.Headers.Add("Authorization", char("Bearer " + obj.Auth.value));
            else
                req.Headers.Add("x-api-key", char(obj.Auth.value));
            end
            req.Headers.Add("anthropic-version", "2023-06-01");
            if obj.Fallbacks
                req.Headers.Add("anthropic-beta", "server-side-fallback-2026-07-01");
                body = [body(1:end-1) ',"fallbacks":"default"}'];
            end
            req.Content = System.Net.Http.StringContent(body, System.Text.Encoding.UTF8, "application/json");
            obj.Cancel = System.Threading.CancellationTokenSource();
            obj.Task = obj.Http.SendAsync(req, obj.Cancel.Token);
            obj.ReadTask = []; obj.Response = []; obj.RetryAt = NaN;
        end

        function poll(obj)
            if ~isvalid(obj) || ~obj.Busy, return; end
            if ~isnan(obj.RetryAt)                       % waiting to retry
                if toc(obj.T0) >= obj.RetryAt, obj.post(); end
                return
            end
            if isempty(obj.ReadTask)
                if ~obj.Task.IsCompleted, return; end
                if obj.Task.IsFaulted || obj.Task.IsCanceled
                    msg = "network error";
                    try, msg = string(obj.Task.Exception.GetBaseException().Message); catch, end
                    obj.retryOrFail(0, msg, ''); return
                end
                obj.Response = obj.Task.Result;
                obj.ReadTask = obj.Response.Content.ReadAsStringAsync();
                return
            end
            if ~obj.ReadTask.IsCompleted, return; end
            status = double(obj.Response.StatusCode);
            txt = char(obj.ReadTask.Result);
            if status == 200
                info = struct("status", status, "attempts", obj.Attempt, "seconds", toc(obj.T0), "cost", 0, "usage", []);
                try
                    resp = jsondecode(txt);
                    [info.cost, info.usage] = EPClaudeClient.price(resp);
                    obj.Cost = obj.Cost + info.cost;
                    for f = string(fieldnames(info.usage))'
                        obj.Usage.(f) = obj.Usage.(f) + info.usage.(f);
                    end
                catch
                end
                obj.done(true, txt, info);
                return
            end
            msg = sprintf("HTTP %d", status);
            try, e = jsondecode(txt); msg = sprintf("HTTP %d: %s", status, e.error.message); catch, end
            if status == 400 && obj.Fallbacks && contains(lower(txt), "fallback")
                obj.Fallbacks = false; obj.Attempt = obj.Attempt - 1;   % this account can't use the beta: send without
                obj.post(); return
            end
            obj.retryOrFail(status, msg, txt);
        end

        function retryOrFail(obj, status, msg, txt)
            again = status == 0 || status == 429 || status >= 500;
            if again && obj.Attempt <= obj.MaxRetries
                obj.RetryAt = toc(obj.T0) + 2 ^ obj.Attempt;
                obj.LastError = msg + " (retrying)";
                return
            end
            obj.LastError = msg;
            info = struct("status", status, "attempts", obj.Attempt, "seconds", toc(obj.T0), "cost", 0, "usage", [], ...
                "message", msg);
            obj.done(false, txt, info);
        end

        function done(obj, ok, txt, info)
            fcn = obj.Fcn;
            obj.cleanup();
            if ~isempty(fcn), fcn(ok, txt, info); end
        end

        function cleanup(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = []; obj.Task = []; obj.ReadTask = []; obj.Response = []; obj.Cancel = [];
            obj.Busy = false; obj.Fcn = []; obj.RetryAt = NaN;
        end
    end
end

function v = getOr(s, f)
v = 0;
if isfield(s, f) && isnumeric(s.(f)) && ~isempty(s.(f)), v = double(s.(f)); end
end

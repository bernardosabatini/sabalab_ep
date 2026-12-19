classdef EPClaudeFake < handle
    %EPCLAUDEFAKE Stand-in for EPClaudeClient: answers from a script, offline.
    %
    %   c = EPClaudeFake(Responder=@(body) responseJson);
    %   c.send(body, @(ok, text, info) ...)    % answers after Delay s, from a timer
    %
    %   Responder gets the request body (JSON text) and returns the response
    %   text, shaped like the Messages API's. For tests of EPAgent without the
    %   network or cost. Bodies keeps every request sent.

    properties
        Responder = []
        Delay (1,1) double = 0.05
        Model (1,1) string = "claude-opus-5-5"
    end

    properties (SetAccess = private)
        Busy (1,1) logical = false
        Requests (1,1) double = 0
        Cost (1,1) double = 0
        Usage = struct("input", 0, "output", 0, "cacheRead", 0, "cacheWrite", 0)
        LastError (1,1) string = ""
        Bodies = strings(0, 1)
    end

    properties (Access = private)
        Timer = []
    end

    methods
        function obj = EPClaudeFake(opts)
            arguments
                opts.?EPClaudeFake
            end
            for f = string(fieldnames(opts))', obj.(f) = opts.(f); end
        end

        function send(obj, body, fcn)
            if obj.Busy, error("EPClaudeClient:busy", "A request is already running."); end
            obj.Busy = true;
            obj.Requests = obj.Requests + 1;
            obj.Bodies(end+1, 1) = string(body);
            obj.Timer = timer(StartDelay=obj.Delay, TimerFcn=@(~, ~) obj.answer(body, fcn), Name="EPClaudeFake");
            start(obj.Timer);
        end

        function cancel(obj)
            obj.kill(); obj.Busy = false;
        end

        function delete(obj)
            obj.kill();
        end
    end

    methods (Access = private)
        function answer(obj, body, fcn)
            obj.kill();
            info = struct("status", 200, "attempts", 1, "seconds", obj.Delay, "cost", 0, "usage", []);
            try
                txt = char(obj.Responder(char(body)));
                [info.cost, info.usage] = EPClaudeClient.price(jsondecode(txt));
                obj.Cost = obj.Cost + info.cost;
                for f = string(fieldnames(info.usage))', obj.Usage.(f) = obj.Usage.(f) + info.usage.(f); end
                ok = true;
            catch e
                txt = ''; ok = false; info.status = 0; info.message = string(e.message);
                obj.LastError = info.message;
            end
            obj.Busy = false;
            fcn(ok, txt, info);
        end

        function kill(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer), stop(obj.Timer); delete(obj.Timer); end
            obj.Timer = [];
        end
    end
end

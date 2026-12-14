function tc = aiTerminalConfig(ai, c)
%AITERMINALCONFIG Terminal configuration for analog input number(s) ai.
%   tc = aiTerminalConfig(ai) returns the mode from rigConfig().aiTerminal,
%   e.g. "SingleEnded" for an input whose negative partner (ai+8) is not
%   connected, or "" (driver default, Differential) if none is set.
if nargin < 2, c = rigConfig(); end
tc = strings(size(ai));
for k = 1:numel(ai)
    f = "ai" + ai(k);
    if isfield(c, "aiTerminal") && isfield(c.aiTerminal, f), tc(k) = c.aiTerminal.(f); end
end
end

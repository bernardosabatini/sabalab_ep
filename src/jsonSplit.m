function [raw, keys] = jsonSplit(txt)
%JSONSPLIT Split a JSON object or array into its top-level parts, as raw text.
%
%   [raw, keys] = jsonSplit('{"a":1,"b":[2,3]}')   % raw = {'1', '[2,3]'}, keys = ["a" "b"]
%   raw = jsonSplit('[{"x":1}, "y"]')               % raw = {'{"x":1}', '"y"'}
%
%   The parts are the exact text of the input (whitespace around them
%   trimmed), so they can be sent back unchanged. jsondecode would not keep
%   them: it turns one-element arrays into scalars and reformats numbers.
%   The Claude API needs assistant content (thinking blocks, tool calls)
%   returned exactly as it came.
txt = char(txt);
raw = {}; keys = strings(1, 0);
i = skipWs(txt, 1);
if i > numel(txt), error("jsonSplit:empty", "Empty JSON."); end
open = txt(i);
if open ~= '{' && open ~= '['
    error("jsonSplit:type", "Not a JSON object or array.");
end
isObj = open == '{';
i = skipWs(txt, i + 1);
if i <= numel(txt) && (txt(i) == '}' || txt(i) == ']'), return; end
while i <= numel(txt)
    if isObj
        if txt(i) ~= '"', error("jsonSplit:key", "Expected a key at %d.", i); end
        e = stringEnd(txt, i);
        keys(end+1) = string(jsondecode(txt(i:e))); %#ok<AGROW>
        i = skipWs(txt, e + 1);
        if txt(i) ~= ':', error("jsonSplit:colon", "Expected ':' at %d.", i); end
        i = skipWs(txt, i + 1);
    end
    e = valueEnd(txt, i);
    raw{end+1} = txt(i:e); %#ok<AGROW>
    i = skipWs(txt, e + 1);
    if i > numel(txt), error("jsonSplit:end", "Unterminated JSON."); end
    if txt(i) == ',', i = skipWs(txt, i + 1); continue; end
    if txt(i) == '}' || txt(i) == ']', return; end
    error("jsonSplit:sep", "Unexpected '%s' at %d.", txt(i), i);
end
error("jsonSplit:end", "Unterminated JSON.");
end

function i = skipWs(t, i)
while i <= numel(t) && any(t(i) == [' ', char(9), char(10), char(13)]), i = i + 1; end
end

function e = stringEnd(t, i)
% t(i) is the opening quote
j = i + 1;
while j <= numel(t)
    c = t(j);
    if c == '\', j = j + 2; continue; end
    if c == '"', e = j; return; end
    j = j + 1;
end
error("jsonSplit:string", "Unterminated string at %d.", i);
end

function e = valueEnd(t, i)
c = t(i);
if c == '"', e = stringEnd(t, i); return; end
if c == '{' || c == '['
    depth = 0; j = i;
    while j <= numel(t)
        c = t(j);
        if c == '"', j = stringEnd(t, j) + 1; continue; end
        if c == '{' || c == '[', depth = depth + 1;
        elseif c == '}' || c == ']'
            depth = depth - 1;
            if depth == 0, e = j; return; end
        end
        j = j + 1;
    end
    error("jsonSplit:nest", "Unterminated value at %d.", i);
end
% number, true, false, null
j = i;
while j <= numel(t) && ~any(t(j) == [',', '}', ']', ' ', char(9), char(10), char(13)]), j = j + 1; end
e = j - 1;
end

function html = mdToHtml(md, title)
%MDTOHTML A small Markdown to HTML converter for reports.
%
%   Headings (#), paragraphs, bullet and numbered lists, tables (| a | b |),
%   images (![alt](file)), fenced code, **bold**, *italic* and `code`.
if nargin < 2, title = "Report"; end
lines = splitlines(string(md));
out = strings(0, 1);
i = 1; n = numel(lines);
while i <= n
    s = lines(i);
    t = strtrim(s);
    if startsWith(t, "```")
        j = i + 1; code = strings(0, 1);
        while j <= n && ~startsWith(strtrim(lines(j)), "```"), code(end+1) = esc(lines(j)); j = j + 1; end %#ok<AGROW>
        out(end+1) = "<pre>" + strjoin(code, newline) + "</pre>"; %#ok<AGROW>
        i = j + 1; continue
    end
    if t == "", i = i + 1; continue; end
    h = regexp(t, "^(#{1,6})\s+(.*)$", "tokens", "once");
    if ~isempty(h)
        k = strlength(h(1));
        out(end+1) = sprintf("<h%d>%s</h%d>", k, inline(h(2)), k); %#ok<AGROW>
        i = i + 1; continue
    end
    if startsWith(t, "|")
        rows = strings(0, 1);
        while i <= n && startsWith(strtrim(lines(i)), "|"), rows(end+1) = strtrim(lines(i)); i = i + 1; end %#ok<AGROW>
        tb = "<table>";
        for r = 1:numel(rows)
            cells = strtrim(split(extractBetween(rows(r), 2, strlength(rows(r)) - 1), "|"))';
            if all(~cellfun(@isempty, regexp(cells, "^:?-{2,}:?$", "once"))), continue; end
            tag = "td"; if r == 1, tag = "th"; end
            tb = tb + "<tr>" + join("<" + tag + ">" + arrayfun(@inline, cells) + "</" + tag + ">", "") + "</tr>";
        end
        out(end+1) = tb + "</table>"; %#ok<AGROW>
        continue
    end
    if ~isempty(regexp(t, "^([-*]|\d+\.)\s", "once"))
        ordered = ~isempty(regexp(t, "^\d+\.", "once"));
        tag = "ul"; if ordered, tag = "ol"; end
        items = strings(0, 1);
        while i <= n && ~isempty(regexp(strtrim(lines(i)), "^([-*]|\d+\.)\s", "once"))
            items(end+1) = "<li>" + inline(regexprep(strtrim(lines(i)), "^([-*]|\d+\.)\s+", "")) + "</li>"; %#ok<AGROW>
            i = i + 1;
        end
        out(end+1) = "<" + tag + ">" + strjoin(items, "") + "</" + tag + ">"; %#ok<AGROW>
        continue
    end
    para = strings(0, 1);
    while i <= n && strtrim(lines(i)) ~= "" && isempty(regexp(strtrim(lines(i)), "^(#|\||```|[-*]\s|\d+\.\s)", "once"))
        para(end+1) = inline(strtrim(lines(i))); i = i + 1; %#ok<AGROW>
    end
    if isempty(para), out(end+1) = "<p>" + inline(t) + "</p>"; i = i + 1; %#ok<AGROW>
    else, out(end+1) = "<p>" + strjoin(para, " ") + "</p>"; end %#ok<AGROW>
end
css = "body{font-family:Segoe UI,Arial,sans-serif;max-width:980px;margin:24px auto;padding:0 16px;color:#222;line-height:1.45}" + ...
    "table{border-collapse:collapse;margin:8px 0;font-size:13px}td,th{border:1px solid #ccc;padding:3px 8px;text-align:left;vertical-align:top}" + ...
    "th{background:#f2f2f2}img{max-width:100%;border:1px solid #ddd}pre{background:#f6f6f6;padding:8px;overflow:auto}" + ...
    "code{background:#f2f2f2;padding:0 3px}h1{font-size:24px}h2{font-size:19px;margin-top:28px}";
html = "<!DOCTYPE html><html><head><meta charset=""utf-8""><title>" + esc(title) + "</title><style>" + css + ...
    "</style></head><body>" + newline + strjoin(out, newline) + newline + "</body></html>";
end

function s = esc(s)
s = replace(string(s), ["&", "<", ">"], ["&amp;", "&lt;", "&gt;"]);
end

function s = inline(s)
s = esc(s);
s = regexprep(s, "!\[([^\]]*)\]\(([^)]+)\)", "<img alt=""$1"" src=""$2"">");
s = regexprep(s, "\[([^\]]+)\]\(([^)]+)\)", "<a href=""$2"">$1</a>");
s = regexprep(s, "`([^`]+)`", "<code>$1</code>");
s = regexprep(s, "\*\*([^*]+)\*\*", "<b>$1</b>");
s = regexprep(s, "(?<![*\w])\*([^*]+)\*(?![*\w])", "<i>$1</i>");
end

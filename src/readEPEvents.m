function ev = readEPEvents(eventsFile)
%READEPEVENTS Read a session's <session>_events.jsonl into a table.
%   Columns: scan, time_s, wallclock, file, type, label, details (struct).
lines = splitlines(strtrim(fileread(eventsFile)));
lines(lines == "") = [];
s = cellfun(@jsondecode, lines, "UniformOutput", false);
n = numel(s);
scan = zeros(n,1); time_s = zeros(n,1);
[wallclock, file, type, label] = deal(strings(n,1));
details = cell(n,1);
for k = 1:n
    scan(k) = s{k}.scan; time_s(k) = s{k}.time_s;
    wallclock(k) = s{k}.wallclock; file(k) = s{k}.file;
    type(k) = s{k}.type; label(k) = s{k}.label;
    details{k} = s{k}.details;
end
ev = table(scan, time_s, wallclock, file, type, label, details);
end

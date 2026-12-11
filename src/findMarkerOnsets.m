function scans = findMarkerOnsets(d, channel)
%FINDMARKERONSETS Absolute scan indices where a recorded digital line goes 0 -> 1.
%   d = readEPData(file);  on = findMarkerOnsets(d, "marker");
%   Use with EPStimulator.MarkerLine wired to a recorded DI line for
%   sample-exact stimulus times.
k = find(d.names == channel, 1);
if isempty(k), error("findMarkerOnsets:channel", "No channel %s.", channel); end
x = d.data(:, k) > 0.5;
i = find(diff([false; x]) == 1);
scans = d.scan(i);
end

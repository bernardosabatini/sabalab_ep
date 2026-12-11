function amps = openRigAmplifiers(channels)
%OPENRIGAMPLIFIERS Open the MultiClamp channels listed in rigConfig.
%   amps = openRigAmplifiers()        % every channel in rigConfig().amp that Commander exposes
%   amps = openRigAmplifiers([1 2])   % these channels; error if one cannot be opened
%   Returns a MultiClamp700B array, ready for EPAcquisition.Amplifier and
%   MultiClampPanel. With no argument, a channel Commander does not expose
%   is skipped with a warning.
arguments
    channels (1,:) double = []
end
c = rigConfig();
strict = ~isempty(channels);
if ~strict, channels = [c.amp.channel]; end
amps = MultiClamp700B.empty;
for ch = channels
    try
        amps(end+1) = MultiClamp700B(Channel=ch, SerialNumber=c.ampSerial); %#ok<AGROW>
    catch e
        if strict, rethrow(e); end
        warning("openRigAmplifiers:skip", "MultiClamp channel %d not available: %s", ch, e.message);
    end
end
end

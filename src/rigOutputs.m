function o = rigOutputs(c)
%RIGOUTPUTS The rig's named outputs, as protocols refer to them.
%   o = rigOutputs()        % from rigConfig()
%   o = rigOutputs(c)
%   o(k): name, kind ("amp" = amplifier command, "ao" = other analog output,
%   "do" = digital line), line ("ao0", "port0/line1"), units, scale (units
%   per volt; analog outputs other than amplifier commands) and channel (the
%   MultiClamp channel for "amp", else NaN).
%   Amplifier commands are named "ch<N> command" and take mV in voltage
%   clamp, pA in current clamp; the others come from c.outputs.
arguments
    c = rigConfig()
end
o = struct("name", {}, "kind", {}, "line", {}, "units", {}, "scale", {}, "channel", {});
for a = c.amp
    if a.aoCommand == "", continue; end
    o(end+1) = struct("name", sprintf("ch%d command", a.channel), "kind", "amp", "line", a.aoCommand, ...
        "units", "mV/pA", "scale", NaN, "channel", a.channel); %#ok<AGROW>
end
if ~isfield(c, "outputs"), return; end
for x = c.outputs
    if upper(x.units) == "TTL" || startsWith(x.line, "port"), kind = "do"; units = "TTL";
    else, kind = "ao"; units = x.units; end
    o(end+1) = struct("name", x.name, "kind", kind, "line", lower(x.line), "units", units, ...
        "scale", x.scale, "channel", NaN); %#ok<AGROW>
end
end

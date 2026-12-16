function t = listNIDevices()
%LISTNIDEVICES Connected NI-DAQmx boards: name, model, serial, and their AI / AO / DI lines.
%   t = listNIDevices()   % table: Name ("Dev1"), Model, Serial (hex), AI, AO, Lines
%   AI and AO are string arrays of channel names ("ai0", ...); Lines the
%   digital lines ("port0/line0", ...).
NET.addAssembly("NationalInstruments.DAQmx");
sys = NationalInstruments.DAQmx.DaqSystem.Local;
names = string(sys.Devices);
n = numel(names);
Name = names(:); Model = strings(n, 1); Serial = strings(n, 1);
AI = cell(n, 1); AO = cell(n, 1); Lines = cell(n, 1);
for k = 1:n
    try
        d = sys.LoadDevice(char(names(k)));
        Model(k) = string(d.ProductType);
        Serial(k) = string(dec2hex(double(d.SerialNumber)));
        AI{k} = short(d.AIPhysicalChannels, names(k));
        AO{k} = short(d.AOPhysicalChannels, names(k));
        Lines{k} = short(d.DILines, names(k));
    catch
        AI{k} = strings(1, 0); AO{k} = strings(1, 0); Lines{k} = strings(1, 0);
    end
end
t = table(Name, Model, Serial, AI, AO, Lines);
end

function s = short(list, dev)
s = erase(string(list), dev + "/");
s = s(:)';
end

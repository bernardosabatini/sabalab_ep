function name = findNIDevice(serial)
%FINDNIDEVICE NI-DAQmx device name (e.g. "Dev1") of the board with this serial number.
%   Device names can change when boards are added; serial numbers do not.
%   serial is hex as shown by NI MAX / Windows, e.g. "2A4ABE9".
arguments
    serial (1,1) string
end
persistent cache
if isempty(cache), cache = dictionary(string.empty, string.empty); end
if isKey(cache, serial)
    name = cache(serial);
    if deviceSerial(name) == hex2dec(serial), return; end
end
NET.addAssembly("NationalInstruments.DAQmx");
sys = NationalInstruments.DAQmx.DaqSystem.Local;
devs = string(sys.Devices);
for d = devs(:)'
    if deviceSerial(d) == hex2dec(serial)
        name = d; cache(serial) = d; return
    end
end
error("findNIDevice:notFound", "No NI board with serial %s is connected (found: %s).", ...
    serial, strjoin(devs, ", "));
end

function s = deviceSerial(name)
try
    s = double(NationalInstruments.DAQmx.DaqSystem.Local.LoadDevice(char(name)).SerialNumber);
catch
    s = NaN;
end
end

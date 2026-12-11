function out = readEPData(binFile, scans, opts)
%READEPDATA Read a sabalab_ep data file (works while the file is still being written).
%
%   d = readEPData("ep_20261210_101500_001.bin")            % whole file
%   d = readEPData(file, [1 10000])                          % scans 1..10000 of this file
%   d = readEPData(file, [], Scaled=false)                   % volts, ignoring channel scale
%
%   d.data   nScans x nChannels (double), scaled to channel units
%   d.time   seconds from session start (absolute, continues across files)
%   d.scan   absolute scan index (0-based) of each row
%   d.names  channel names;  d.units  channel units;  d.meta  sidecar metadata
%   d.(name) each channel as its own column, for convenience

arguments
    binFile (1,1) string
    scans double = []
    opts.Scaled (1,1) logical = true
end

meta = jsondecode(fileread(replace(binFile, ".bin", ".json")));
ch = meta.channels;
nCh = numel(ch);
bytesPerScan = 4 * nCh;

info = dir(binFile);
nAvail = floor(info.bytes / bytesPerScan);       % only whole scans
if isempty(scans), scans = [1 nAvail]; end
scans(2) = min(scans(2), nAvail);
n = max(0, scans(2) - scans(1) + 1);

fid = fopen(binFile, "r");
cleanup = onCleanup(@() fclose(fid));
fseek(fid, (scans(1) - 1) * bytesPerScan, "bof");
x = fread(fid, [nCh n], "single=>double")';

if opts.Scaled
    x = x .* reshape([ch.scale], 1, []);
end

out.data = x;
out.scan = meta.firstScan + (scans(1)-1 : scans(1)-1+n-1)';
out.time = out.scan / meta.rate;
out.names = string({ch.name});
out.units = string({ch.units});
out.meta = meta;
for k = 1:nCh
    out.(matlab.lang.makeValidName(ch(k).name)) = x(:, k);
end
end

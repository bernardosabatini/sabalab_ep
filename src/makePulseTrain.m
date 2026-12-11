function [w, t] = makePulseTrain(rate, opts)
%MAKEPULSETRAIN Build a square pulse train waveform (column vector, volts).
%
%   w = makePulseTrain(10000, Amplitude=5, Width=0.001, Number=10, Frequency=20, Delay=0.05)
%
%   Delay      s before the first pulse          (default 0.01)
%   Width      s per pulse                       (default 0.001)
%   Number     pulses                            (default 1)
%   Frequency  Hz between pulse onsets           (default 10; ignored if Number = 1)
%   Amplitude  volts                             (default 1)
%   Baseline   volts between pulses              (default 0)
%   Post       s of baseline after the last pulse (default 0.01)
%
%   The first and last samples are always at Baseline.
arguments
    rate (1,1) double {mustBePositive}
    opts.Amplitude (1,1) double = 1
    opts.Width (1,1) double {mustBePositive} = 0.001
    opts.Number (1,1) double {mustBeInteger, mustBePositive} = 1
    opts.Frequency (1,1) double {mustBePositive} = 10
    opts.Delay (1,1) double {mustBeNonnegative} = 0.01
    opts.Baseline (1,1) double = 0
    opts.Post (1,1) double {mustBeNonnegative} = 0.01
end
period = 1 / opts.Frequency;
if opts.Number > 1 && opts.Width >= period
    error("makePulseTrain:width", "Width (%g s) must be shorter than the period (%g s).", opts.Width, period);
end
nWidth = max(1, round(opts.Width * rate));
% 1-based onsets; +2 keeps sample 1 at baseline even with Delay = 0
onsets = round((opts.Delay + (0:opts.Number-1) * period) * rate) + 2;
n = onsets(end) + nWidth - 1 + round(opts.Post * rate) + 1;   % at least one baseline sample after
w = repmat(opts.Baseline, n, 1);
for k = 1:numel(onsets)
    w(onsets(k) : onsets(k) + nWidth - 1) = opts.Amplitude;
end
t = (0:numel(w)-1)' / rate;
end

function c = rigConfig()
%RIGCONFIG Wiring of this rig. Edit here when cables move.
%
%   c.amp(k) describes MultiClamp channel k: which AI records its primary and
%   secondary outputs and which AO drives its external command. NaN / "" =
%   not wired (or not yet verified), and that output is not recorded.

c.niSerial = "2A4ABE9";          % NI USB-6453 that the amplifier is wired to (was Dev1)
c.ampSerial = "00106611";        % MultiClamp 700B

c.amp(1) = struct("channel", 1, ...
    "aiPrimary", 0, ...          % AI0 <- primary output (verified 2026-12-11)
    "aiSecondary", 1, ...        % AI1 <- secondary output (verified 2026-12-11)
    "aoCommand", "ao0", ...      % AO0 -> external command
    "vcCmdSensitivity", 0.020);  % 20 mV/V, measured; not readable via SDK
c.amp(2) = struct("channel", 2, ...
    "aiPrimary", NaN, ...        % 2026-12-11: its outputs are on no AI of this board (checked
    "aiSecondary", NaN, ...      % all 32 by changing its output gains); maybe the 2nd board
    "aoCommand", "", ...
    "vcCmdSensitivity", NaN);

% single-channel names kept for existing callers (channel 1)
c.ampChannel = 1;
c.aiCurrent = c.amp(1).aiPrimary;
c.aiSecondary = c.amp(1).aiSecondary;
c.aoCommand = c.amp(1).aoCommand;
c.vcCmdSensitivity = c.amp(1).vcCmdSensitivity;
end

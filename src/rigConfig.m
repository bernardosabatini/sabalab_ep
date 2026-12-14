function c = rigConfig()
%RIGCONFIG Wiring of this rig. Edit here when cables move.
%
%   c.amp(k) describes MultiClamp channel k: which AI records its primary and
%   secondary outputs and which AO drives its external command. NaN / "" =
%   not wired (or not yet verified), and that output is not recorded.

c.niSerial = "2A4ABE9";          % NI USB-6453 that the amplifier is wired to (was Dev1)
c.ampSerial = "00106611";        % MultiClamp 700B
c.dataDir = "C:\data\sabalab_ep";  % default save folder for EPRig

c.amp(1) = struct("channel", 1, ...
    "aiPrimary", 0, ...          % AI0 <- primary output (verified 2026-12-11)
    "aiSecondary", 1, ...        % AI1 <- secondary output (verified 2026-12-11)
    "aoCommand", "ao0", ...      % AO0 -> external command
    "vcCmdSensitivity", 0.020, ...  % 20 mV/V, measured; not readable via SDK
    "icCmdSensitivity", 400e-12);   % 400 pA/V, from Commander's telegraph
c.amp(2) = struct("channel", 2, ...
    "aiPrimary", 2, ...          % AI2 <- primary output (verified 2026-12-14 by its gain)
    "aiSecondary", 3, ...        % AI3 <- secondary output (verified 2026-12-14; read single-ended, below)
    "aoCommand", "ao1", ...      % AO1 -> external command (verified 2026-12-14, measureCell)
    "vcCmdSensitivity", 0.020, ...  % 20 mV/V, from Commander's telegraph
    "icCmdSensitivity", 400e-12);   % 400 pA/V, from Commander's telegraph

% Terminal configuration of AIs that are not read differentially. Each AIn
% pairs with AI(n+8) as its negative input; if that one is not connected the
% input picks up mains noise. "SingleEnded" = referenced to AI GND.
% AI11 is unconnected (2026-12-14): AI3 differential 43 mV rms, single-ended 0.9 mV.
c.aiTerminal = struct("ai3", "SingleEnded");

% single-channel names kept for existing callers (channel 1)
c.ampChannel = 1;
c.aiCurrent = c.amp(1).aiPrimary;
c.aiSecondary = c.amp(1).aiSecondary;
c.aoCommand = c.amp(1).aoCommand;
c.vcCmdSensitivity = c.amp(1).vcCmdSensitivity;
end

function c = rigConfig()
%RIGCONFIG Hardware identity and wiring for this rig. Edit here, not in the classes.
c.niSerial = "2A4ABE9";          % NI USB-6453 that the amplifier is wired to (was Dev1)
c.ampSerial = "00106611";        % MultiClamp 700B
c.ampChannel = 1;
c.aiCurrent = 0;                 % AI0 <- MultiClamp primary output
c.aiSecondary = 1;               % AI1 <- MultiClamp secondary output (found 2026-12-11)
c.aoCommand = "ao0";             % AO0 -> MultiClamp external command
% VC external command sensitivity (amplifier volts per AO volt). Set in Commander and NOT
% readable through the SDK; 20 mV/V measured on 2026-12-11 against Commander's Vm meter.
c.vcCmdSensitivity = 0.020;
end

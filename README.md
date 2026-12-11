# sabalab_ep

Continuous electrophysiology acquisition in MATLAB (Data Acquisition Toolbox, NI-DAQmx).
Records the chosen analog and digital inputs without interruption and streams every
block straight to disk. Pulses to the cell or stimulator are launched on demand as a
separate output task, so they never interrupt the recording. MultiClamp 700B settings
can be read, set and saved with the data.

Developed on a USB-6453 (`Dev1`), MATLAB R2026a.

## Quick start

```matlab
addpath("C:\ClaudeCode\sabalab_ep\src")

acq = EPAcquisition(SaveDir="D:\data\2026-12-10\cell1", Rate=10000, ...
    AIChannels=0:2, AINames=["Im","Vm","aux"], ...
    AIScale=[1000 100 1], AIUnits=["pA","mV","V"], ...   % units per volt at the board
    DILines="port0/line0:2", DINames=["cam","laser","marker"]);
acq.start();

stim = EPStimulator(Acquisition=acq, AOChannels=["ao0","ao1"], AONames=["cmd","stim"]);
stim.pulseTrain("stim", Amplitude=5, Width=0.0005, Number=10, Frequency=20, Delay=0.1);

acq.logEvent("note", "drug on");
acq.newFile("after drug");        % new file, no gap in the data
acq.stop();
```

## Files

Each session writes, into `SaveDir`:

| File | Contents |
|---|---|
| `<base>_<yyyyMMdd_HHmmss>_NNN.bin` | single-precision volts, interleaved scan by scan (`nChannels` values per scan); digital lines as 0/1 |
| `<...>_NNN.json` | rate, channels (name, source, scale, units), `firstScan`, start/stop time, amplifier state; `complete` is true once closed |
| `<base>_<yyyyMMdd_HHmmss>_events.jsonl` | one JSON event per line: start, stop, newfile, stim, notes |

Scan numbers are absolute within a session and continue across files, so `scan / rate`
is time from session start. Files can be read while they are still being written.

```matlab
d  = readEPData("...\ep_20261210_101500_001.bin");   % d.data, d.time, d.Im, d.Vm, ...
ev = readEPEvents("...\ep_20261210_101500_events.jsonl");
```

## Timing

- All inputs share one hardware clock.
- Stimulus launches are logged in software, good to a few ms. For sample-exact
  times set `stim.MarkerLine = "port0/line8"`: that line goes high for each
  waveform. Wire it to a recorded DI line and use `findMarkerOnsets(d, "marker")`.
  (The USB-6453 does not expose its AI sample clock or AO loopback to other tasks,
  so this is the way to get exact alignment.)
- The toolbox delivers whole blocks (`BlockSeconds`, default 0.1 s); on `stop()` up to
  one block of the latest data is not delivered. Recording is gap-free while running.

## Controlling the amplifier

Run the MultiClamp from this program rather than from Commander: open the control panel and give the
same amplifier objects to the recording.

```matlab
amps = openRigAmplifiers();          % every MultiClamp channel in rigConfig that Commander exposes
p = MultiClampPanel(amps);           % control window, one column per channel
acq = EPAcquisition(SaveDir="D:\data\cell1", AIChannels=0:1, Amplifier=amps);
acq.start();
```

The panel covers mode (VC / I=0 / IC), holding, seal test, pipette offset, VC compensation (fast
and slow capacitance, whole cell, Rs compensation), IC bridge balance and capacitance
neutralization, both outputs' signal, gain, low-pass and AC coupling, the Auto buttons, Pulse and
Zap, with live Vm/Im meters and the feedback resistor. It re-reads the amplifier every 0.5 s,
so it also shows changes made in Commander. Values the amplifier does not accept snap to the
nearest it does (for example a 5 kHz low-pass becomes 6 kHz). The panel always shows what the
amplifier reports.

![MultiClamp control panel](docs/multiclamp_panel.png)

### What the recording keeps track of

Every amplifier change is logged as an `amplifier` event in `<session>_events.jsonl`. Its
`details` hold the channel, the `source` and each changed setting with its old and new value.

| Change made... | Found | Logged at |
|---|---|---|
| in this program (panel, `mc.set`, `mc.run`, ...) | immediately (`SettingsChanged` event) | the scan it was made, to a few ms |
| in Commander or on the amplifier | by polling: signal, gain, filters, mode and Rf every block (0.1 s); everything else every 1 s | the block it was found in (up to 0.1 s late) |

A change to anything that alters what a recorded output means starts a new file at that scan:
mode, output signal, gain, low-pass or high-pass filter, or feedback resistor. Each file
therefore has one scale and one filter setting, and its `.json` holds the full amplifier
state (`amplifier` for the first channel, `amplifiers` for all of them). Other changes, such as
holding or compensation, are logged as events and don't start a new file. Changes made in
Commander can leave up to 0.1 s of mis-scaled data before the split. That's one reason to
change settings here.

## MultiClamp 700B

`MultiClamp700B` wraps Molecular Devices' `AxMultiClampMsg.dll` through a small .NET bridge
(`src/dotnet/MultiClampMsg.cs`). The bridge is compiled on first use with the C# compiler built into
Windows, so MATLAB needs no C compiler. MultiClamp 700B Commander must be running.
`MultiClamp700B.listAmplifiers()` shows what Commander can see.

Every SDK setting is reachable by name, in SI units (V, A, Ω, F, s, Hz; Rs correction and
prediction in %). `mc.list()` shows them all with units and current values.

```matlab
mc = MultiClamp700B();                         % amplifier/channel from rigConfig
mc.setMode("VC");
mc.set("Holding", -0.070); mc.set("HoldingEnable", true);
mc.run("AutoPipetteOffset"); mc.run("AutoFastComp"); mc.run("AutoWholeCellComp");
mc.set("RsCompCorrection", 70); mc.set("RsCompPrediction", 70); mc.set("RsCompEnable", true);
mc.setPrimarySignal("Im"); mc.set("PrimarySignalGain", 2); mc.set("PrimarySignalLPF", 2000);
s = mc.getAll();  ...  mc.restore(s);         % snapshot and put back (per mode)

acq.Amplifier = mc;    % AI0 scaled automatically; settings saved in each file's .json
```

Recording with `acq.Amplifier = mc` (or an array of channels) scales each channel's primary
and secondary output AIs (from `rigConfig`) using the amplifier's live state. Currents are
saved in pA and potentials in mV. Each channel's metadata records what it carried in
`signal` and which amplifier channel it came from in `amplifierChannel`. See
"What the recording keeps track of" above.

Verified on the model cell (`tests/testMultiClampControl`, 48 checks, settings restored
afterwards): every setting writes and reads back, and holding, signal selection and gain
have the expected effect on AI0/AI1. Scales, all multiplied by the output gain: Im = Rf V/A
(primary in VC; secondary in VC and IC), Vm = 10 V/V (either output), secondary Vp = 1 V/V. SDK quirks found on the rig:

- `TestSignalFrequency`: the SDK setter takes a *period* in seconds while the getter returns
  Hz. `set()` converts, so always pass Hz.
- `SecondarySignalLPF` accepts only 10 kHz or 100 kHz (bypass).
- In IC, the primary output's current signals ("Im", "Icmd") did not reliably follow injected
  holding current, so they are saved unscaled. Record IC current on the secondary output ("Im").
- The auto functions can take more than 3 s, so `run("Auto...")` allows 15 s.
- `ZapDuration` and `BuzzDuration` read back as garbage (~1e-41) in alternate modes, so the
  recording does not track them.
- The meters lag a setting change by about 0.5 s.
- Channel 2 is cabled, but Commander shows only the Channel 1 panel and reports channel 2 as
  "not open" to the SDK. Its AI/AO wiring in `rigConfig` is unset until it can be verified;
  `openRigAmplifiers()` skips it with a warning.

## Rig configuration

`src/rigConfig.m` holds the hardware identity and wiring. The classes find the NI board by
**serial number** (`2A4ABE9`, currently `Dev1`) with `findNIDevice`, so adding a second board
cannot redirect acquisition or outputs to it. `c.amp(k)` gives each MultiClamp channel's
wiring. Channel 1 is on AI0 (primary output), AI1 (secondary output) and AO0 (external
command, 20 mV/V). The command sensitivity is a Commander setting that the SDK can't read,
so it is stored in `rigConfig`.

## Cell parameters

```matlab
r = measureCell()            % +10 mV steps, 10 repeats at 100 kHz: Rs, Rm, Cm
```

Current scaling comes from the amplifier (feedback resistor x gain). On the model cell
(2026-12-11): Rs 9.6 MΩ, Rm 500 MΩ, Cm 36 pF (35.5 pF from transient charge), tau 341 µs.

![model cell test pulse](docs/model_cell_test_pulse.png)

## Tests (need the board)

```matlab
cd tests
testAcquisitionHardware   % 3 AI + 3 DI, 4 s, mid-run rollover; checks no scans lost
testStimulatorHardware    % 0 V launches during recording; drives nothing
% MODEL CELL ONLY (they change amplifier settings and put them back):
testMultiClampControl     % every setting, holding/signal/gain effects, auto functions, IC
testAmplifierScaling      % gain/filter changes, ours and "Commander's", mid-recording -> new files, events
testMultiClampPanel       % drives the control window while recording; saves a screenshot
```

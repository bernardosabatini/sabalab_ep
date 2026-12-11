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

## MultiClamp 700B

`MultiClamp700B` wraps Molecular Devices' `AxMultiClampMsg.dll` through a small .NET bridge
(`src/dotnet/MultiClampMsg.cs`). The bridge is compiled on first use with the C# compiler built into
Windows, so MATLAB needs no C compiler. MultiClamp 700B Commander must be running.
Reading state is tested on channel 1 of amplifier 00106611; setting values is not yet tested.
`MultiClamp700B.listAmplifiers()` shows what Commander can see.

```matlab
mc = MultiClamp700B(Channel=1);
mc.setMode("VC"); mc.setHolding(-0.070); mc.setHoldingEnable(true);
acq.Amplifier = mc;               % state saved in each file's .json
```

## Tests (need the board)

```matlab
cd tests
testAcquisitionHardware   % 3 AI + 3 DI, 4 s, mid-run rollover; checks no scans lost
testStimulatorHardware    % 0 V launches during recording; drives nothing
```

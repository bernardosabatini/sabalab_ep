# sabalab_ep

Continuous electrophysiology acquisition in MATLAB (Data Acquisition Toolbox, NI-DAQmx).
Records the chosen analog and digital inputs without interruption and streams every
block straight to disk. Pulses to the cell or stimulator are launched on demand as a
separate output task, so they never interrupt the recording. MultiClamp 700B settings
can be read, set and saved with the data.

Developed on a USB-6453 (`Dev1`), MATLAB R2026a.

## The rig window

```matlab
addpath("C:\ClaudeCode\sabalab_ep\src")
app = EPRig();                     % saves to rigConfig().dataDir (C:\data\sabalab_ep)
```

**Scope** sends a repeating test pulse on the chosen channels (`EPScope`): a 10 ms step,
5 mV in voltage clamp or −50 pA in current clamp, added to the amplifier's holding. The
command and the response share one hardware clock, so the pulses line up exactly. The
last few pulses are averaged and analysed, with the same analysis as `measureCell`
(`analyzeTestPulse`):

- **Voltage clamp**: Rt (the pipette resistance in the bath, then the seal) and the
  holding current. Once in a cell it adds Rs, Rm, Cm and tau from the fitted transient
  (red).
- **Current clamp**: input resistance, tau, Cm and resting potential.
- Below each trace, Rt over time on a log axis, to follow the seal forming. **Clear trend**
  starts it again.

Step size and averaging apply within about 1 s. Changing a channel or the step length
restarts the pulse. Mode, gain and command sensitivity follow the amplifier (Commander's
telegraphs).

![scope](docs/rig_scope.png)

**Record** records the chosen inputs continuously to disk (`EPAcquisition`) and shows a
chart-recorder display (`EPChart`). It scrolls the last *Window* seconds as a min/max
envelope, so no spike is lost to thinning, in pA / mV from the amplifier's live settings.
It also offers:

- **New file**: starts a new file with no gap in the data.
- **Notes**: type and press Enter, or **Mark**; each is logged at its scan and drawn
  on the chart.
- New files, including those an amplifier change starts, are marked in grey.
- **RC check every (s)**: while recording, plays the scope's test pulse on each recorded
  channel at that interval. The pulse size and length come from the Scope tab, as a burst
  of 5 pulses. It shows Rt, Rs, Rm, Cm and the holding current (VC), or Rin, tau and Cm
  (IC), per channel, the same analysis as the scope (`EPRCCheck`). Each check is logged as
  an `rccheck` event with its values, so access can be followed through a recording.
  - Alignment: the step edge is found, to a fraction of a sample, in the amplifier's
    command readout (the secondary output: Vm in VC, Im in IC), so record the secondary
    too. Without it, the logged time and, in VC, the capacitive transient are used, which
    is coarser.
  - The check pauses while a protocol runs, since both use the command outputs, and
    resumes after it.
- **Smart IV (current clamp)**: pick a channel and the **mV per step** (default 10),
  then **Run IV** while recording (`EPSmartIV`; design in
  [docs/smart_buttons_design.md](docs/smart_buttons_design.md)). It:
  1. measures the cell: a recent current-clamp RC check if its pulse was long enough
     (≥ 5 tau), otherwise a probe of five −20 pA, 100 ms pulses. It refuses if the
     channel isn't in current clamp, Vrest is above −40 mV, or Rin is outside
     20 MΩ–5 GΩ;
  2. plans the steps: current per step = mV per step ÷ Rin, rounded to 1, 2, 2.5 or 5 ×
     10ⁿ pA, with the first sweep aimed at −110 mV;
  3. adapts after each sweep:
     - it adds a deeper sweep if the first fell short of −110 mV;
     - if the first overshot (the cell is more resistive than measured), it re-plans
       from that sweep;
     - below threshold, it scales each step from the local I–V slope, so Vm moves about
       the requested mV;
     - at the first spike, two sweeps bisect the rheobase;
  4. stops at full spiking: the spike count stops rising for 2 sweeps, depolarization
     block, 10 spiking sweeps, 1 nA, or Vm above −10 mV without a spike.

  Steps are 500 ms, every 3 s, on top of the amplifier's own holding current, which is
  never changed. A results window shows the traces, the I–V curve (steady state and sag
  peak), the f–I curve and a summary:
  - Vrest, Rin, tau, Cm;
  - sag ratio;
  - rheobase;
  - spike threshold, amplitude, half-width and AHP;
  - maximum rate and adaptation.

  Each sweep is logged as a `smart iv` event (start, every sweep with its numbers, end
  with the summary), and the summary is saved as `<file>_iv<N>.json` plus a PNG next to
  the data. The RC check pauses during the run. From a script:
  `app.runSmartIV(2, 10)`, or with other settings: `app.runSmartIV(2, 10, StepMs=1000)`.

  ![smart IV on a model neuron](docs/smart_iv.png)

The board runs one analog input task at a time, so starting a recording stops the scope,
and the scope can't start while recording. **Amplifier...** opens `MultiClampPanel` on the
same amplifier objects, so changes made there are logged in the recording.

![record](docs/rig_record.png)

**Protocols** builds output patterns and runs them during a recording (`ProtocolsPanel`):

- **Patterns** are named sums of pulse trains. Each train has a delay, number, period,
  width, amplitude, a step added at each later pulse, and a shape: square, ramp up or ramp
  down. A pattern has units: `mV` or `pA` for an amplifier command (by mode), `V` or a
  custom unit for other analog outputs, or `TTL` for a digital line, where trains are ORed.
  It also has a baseline and a length (0 means the last pulse + 10 ms). The preview shows
  the sum, with each train dashed.
- **Sweeps** say which pattern each named output plays. The outputs are
  `ch1 command`, `ch2 command`, and the **Other outputs** on the Settings tab.
- **Protocols** list steps: a sweep, its repeats, the interval between sweep starts, and
  optionally one train field (amplitude, step, width, number, delay or period) that changes
  by a fixed amount on each repeat, for I-V and F-I families. The preview overlays the
  family the selected step plays.
- **Run / Pause / Stop** run a protocol; Stop ends it after the sweep that is playing. The
  Record tab has a protocol picker and Run too.
- Problems are listed at the bottom: units that don't fit an output, a sweep longer than
  its interval, a width over the period, and so on. A protocol with errors doesn't run.

How a run works:
- A protocol needs a recording in progress.
- Before anything plays, each sweep is checked against the amplifier: an `mV` pattern plays
  only in voltage clamp, a `pA` pattern only in current clamp. Commands are converted with
  Commander's telegraphed command sensitivity, or the settings' value.
- Each sweep is logged as a `stim` event with:
  - the protocol, step and repeat;
  - the changed value;
  - for each output: its pattern, mode, sensitivity and peak volts.
  Sweeps are also marked in green on the chart.
- Sweep starts are software-timed from the protocol start, usually within about 0.1 s.
  The logged scan is good to a few ms. For sample-exact onsets, set a **Marker line** on
  the Settings tab and record it as a digital input: it is high during every sweep.
- The output task is released when the protocol ends, so the scope can use the AOs again.

![protocols](docs/rig_protocols.png)

The library is one JSON file: `config/protocols.json`, not tracked by git, with
**Load...**, **Save** and **Save as...**. Without it, the tab starts with a few examples.
Outputs are named, so a library works on any rig with outputs of the same names.

```matlab
lib = EPLibrary();                                 % config/protocols.json, or the examples
p = EPPattern.new("IV step", "pA");
p.trains = EPPattern.train(Delay=100, Width=500, Amplitude=-100);
lib.put("patterns", p);
[y, t] = EPPattern.build(p, 10000);                % the waveform, in pA
lib.plan("IV -100 to +50 pA")                      % every sweep, with its time and value
r = EPProtocolRunner(Library=lib, Acquisition=acq, Amplifiers=amps);
r.run("IV -100 to +50 pA");                        % while acq records
```

**Agent** lets Claude plan and run experiments from a goal in plain English
(`EPAgent`; design in [docs/experiment_agent_design.md](docs/experiment_agent_design.md)):

1. Fill in the **context**: cell and prep, internal solution, bath and drugs, temperature.
   Claude uses it to choose holding potentials (chloride reversal, for instance). It is
   kept between sessions.
2. Pick the channel, the time and cost limits, and type a **goal**, e.g. "Run a series of
   experiments to characterize the active and passive properties of this cell and of its
   spontaneous inputs". Press **Ask Claude** (during a recording).
3. Claude proposes a **plan**. **Approve**, **Approve with its amplifier changes** (the
   mode and holding changes it lists then run without asking, in that order), or
   **Revise** with a comment.
4. Claude runs the rig's tools one at a time and adapts to the results:
   - `rc_check`: Rs, Rm, Cm and Ihold, or Vrest, Rin, tau and Cm;
   - `set_mode` and `set_holding`, which ask you unless pre-approved;
   - `run_smart_iv`: the Smart IV;
   - `record_spontaneous`: spontaneous EPSCs and IPSCs or PSPs, found by template
     matching, with frequency, amplitude, rise, decay and charge;
   - `run_protocol`, `wait`, `add_note`;
   - `ask_user`, for drug steps for instance: the rig doesn't control perfusion.
5. The log shows every step and Claude's reasons. **Pause** finishes the current step and
   starts nothing new; **Stop** ends now.
6. At the end the starting mode and holding are restored. The report (Claude's text, a
   table of every measurement, the figures and the log) is saved next to the data as
   `<file>_agentN.md` and `.html`, with a `.json` audit trail of the whole conversation.
   **Open report** shows it.

Safety:
- Claude can only call these tools, and MATLAB enforces their limits (holding −100 to
  +20 mV or ±300 pA, IV up to 1.5 nA, and so on).
- Before each stimulating step the cell's health is checked: Rs over 30 MΩ or up by
  half, a large holding current, Vrest above −40 mV. If something is wrong the agent
  pauses and asks you. A lost cell (Rt over 5 GΩ or under 20 MΩ) stops the run.
- Every step is logged in the recording as an `agent` event.

**Simulated cell** runs the same thing on a model neuron with synaptic events
(`EPAgentSim`), with no recording or amplifier.

The agent needs an Anthropic API key and internet: set `ANTHROPIC_API_KEY` (or
`setSecret("anthropic")`), or sign in with `ant auth login`. It calls Claude Opus 5.5
over HTTPS without blocking the recording (`EPClaudeClient`). The cost so far is shown
live, and the run stops at its limit.

![agent tab](docs/agent_tab.png)

```matlab
app.runAgent("Characterize this cell's passive and active properties", Channel=2)
app.runAgent(goal, Simulated=true, MaxMinutes=10)
```

## Quick start (scripting)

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
| `<base>_<yyyyMMdd_HHmmss>_events.jsonl` | one JSON event per line: start, stop, newfile, stim, notes, rccheck, smart iv, spontaneous, agent |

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
| in Commander or on the amplifier | mode, signals, gains, low-pass, whole-cell: from Commander's telegraphs, checked every block (0.1 s), every channel. High-pass, holding, other compensation: re-read every 1 s on the channel already selected | the block it was found in (up to 0.1 s late) |

**Telegraphs and channel selection.** The SDK addresses one channel per process at a time.
Switching channels takes about 60 ms and also switches Commander's visible tab ("V-Clamp 1"
vs "V-Clamp 2"). Polling both channels would therefore make Commander flip tabs under the
user's mouse. Instead, the recording and the panel subscribe to Commander's telegraphs
(`MultiClamp700B.telegraph()`, `src/dotnet/MultiClampTelegraph.cs`). Commander pushes a
packet for each channel whenever its mode, output signals, gains, low-pass filters,
whole-cell compensation or external command sensitivity change. A channel's settings are
re-read only after such a packet arrives or after a change made here. The settings
Commander does not telegraph are checked only on the channel the SDK already has selected,
so a Commander change to holding or high-pass on the other channel is caught the next time
that channel is read. The meters are shared by both channels and need no switching. A panel
refresh of both channels takes about 1 ms.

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
- The meters lag a setting change by about 0.5 s. `GetMeterValue` indexes four meters shared
  by both channels (ch1 V, ch1 I, ch2 V, ch2 I); `getMeter(1|2)` picks this channel's.
- Channel selection is per process (see above). Every bridge call re-selects its own channel
  if another object was last.
- Telegraphs carry the external command sensitivity, which the SDK cannot read: 20 mV/V in
  VC and 0.4 nA/V in IC on this rig. It is saved in each file's amplifier state
  (`extCmdSensitivity`).
- AI3 (channel 2's secondary output) picks up about 43 mV rms of mostly 60 Hz noise in
  differential mode. It comes in on AI11, AI3's negative input: AI3 read single-ended is
  quiet (0.9 mV rms), and AI11 alone carries the 43 mV. AI9, AI1's negative input, is fine
  (AI1 differential 0.1 mV rms). So `rigConfig` reads AI3 single-ended
  (`c.aiTerminal.ai3 = "SingleEnded"`), which brings it to 0.8 mV rms. Each file's
  channel list records the mode used (`terminal`). `EPAcquisition.AITerminalConfig`
  overrides it, either one value for all inputs or one per input. Once AI11 is connected
  to the cable's shield, remove that line to go back to differential.
- AI1's DC offset moved by about 46 mV (4.6 mV of Vm) during the afternoon of 2026-12-11; the
  scale stayed at exactly 10 V/V. Check the grounding if absolute Vm matters.

## Rig configuration

`rigConfig()` returns the hardware identity and wiring. Everything reads it when it
starts: acquisition, stimulator, scope, `measureCell` and the amplifier classes. The
classes find the NI board by **serial number** (`2A4ABE9`, currently `Dev1`) with
`findNIDevice`, so adding a second board cannot redirect acquisition or outputs to it. A
second USB-6453 (serial 2A4ABDE, currently `Dev2`) is attached and is not used.
`c.amp(k)` gives each MultiClamp channel's wiring. Channel 1 is on AI0 (primary output),
AI1 (secondary output) and AO0 (external command, 20 mV/V). Channel 2 is on AI2, AI3 (read
single-ended) and AO1 (also 20 mV/V). The command sensitivity is a Commander setting that
the SDK can't read, so it is stored here too. While Commander is running, its telegraphed
value is used instead.

**Settings tab.** The Settings tab of `EPRig` edits all of this:
- the board, chosen from the connected boards and shown by name, model and serial;
- the MultiClamp serial and the data folder;
- for each amplifier channel: whether it is used, the AI for each output and that AI's
  terminal mode, the command AO, and the VC/IC command sensitivities.
- **Other outputs** that protocols can drive: a name, an AO or digital line, units and a
  scale (units per volt, 1 for V). Digital lines take TTL patterns.
- the **Marker line**: a digital line held high during every protocol sweep.

It checks the wiring as you edit:
- **Errors**, which block Apply: an AI or AO used twice, or a differential input whose
  negative line (AIn+8) is in use.
- **Warnings**: the board isn't connected, or a line isn't on it.

The buttons:
- **Load...** and **Save as...** read and write settings JSON files, one per rig layout.
- **Defaults** gives the built-in values.
- **Apply** writes the form to `config/rig.json`, the active settings that `rigConfig()`
  reads. It then reopens the amplifiers and rebuilds the Scope and Record tabs. Apply is
  refused while recording.

`config/rig.json` is not tracked by git: each rig keeps its own. Without it,
`rigConfig()` returns the defaults written in `src/rigConfig.m`. From scripts:

```matlab
c = rigConfig();                       % active settings (or the defaults)
c = rigConfig("C:\rigs\oneChannel.json");
c.amp(2) = [];  saveRigConfig(c, "C:\rigs\oneChannel.json");
saveRigConfig(c);                      % make them active
listNIDevices()                        % connected boards: name, model, serial, AI / AO / lines
```

## Cell parameters

```matlab
r = measureCell()            % +10 mV steps, 10 repeats at 100 kHz: Rs, Rm, Cm
r = measureCell(Channel=2)   % channel 2, using its wiring from rigConfig
```

Current scaling comes from the amplifier (feedback resistor x gain). The command
sensitivity comes from Commander's telegraph, falling back to `rigConfig`. On the model
cells (2026-12-14, ±10 mV steps):

| Channel | Rs | Rm | Cm (fit / charge) | tau |
|---|---|---|---|---|
| 1 | 9.6 MΩ | 498–500 MΩ | 36.2 / 35.3 pF | 342 µs |
| 2 | 10.0 MΩ | 499–501 MΩ | 36.2–36.3 / 35.2 pF | 355 µs |

![model cell test pulse](docs/model_cell_test_pulse.png)

## Tests (need the board)

```matlab
cd tests
testPatterns              % NO HARDWARE: trains, sums, TTL, library JSON, plans, mV/pA -> volts
testProtocolsPanel        % NO HARDWARE: the Protocols editor driven headless; screenshots
testSmartIV               % NO HARDWARE: smart IV decisions on a model neuron; spike detection
testAgent                 % NO HARDWARE: experiment agent with scripted Claude on a simulated cell; event detection
testAgentRig              % NO HARDWARE: the Agent tab end to end on a simulated cell; screenshot
testAcquisitionHardware   % 3 AI + 3 DI, 4 s, mid-run rollover; checks no scans lost
testStimulatorHardware    % 0 V launches during recording; drives nothing
% MODEL CELL ONLY (they change amplifier settings and put them back):
testMultiClampControl     % every setting, holding/signal/gain effects, auto functions, IC
testAmplifierScaling      % gain/filter changes, ours and "Commander's", mid-recording -> new files, events
testMultiClampPanel       % drives the control window while recording; saves a screenshot
% MODEL CELLS ONLY (drive the command AOs; settings unchanged):
testRigWindow             % scope on both channels (model-cell values), then record: note, new file, chart
testRigSettings           % Settings tab: checks, save/load JSON, apply (rebuilds; ch2 scope after)
testProtocolHardware      % protocol on ch1 in its current mode (small steps): delivered steps, logged onsets, Stop
testRCCheck               % RC check while recording vs the scope, both channels; pauses during a protocol
% MODEL CELL ONLY (switches the channel to IC for the test and back):
testSmartIVHardware       % smart IV on ch2: Rin, 10 mV spacing, delivered currents, events, JSON, PNG
testAgentHardware         % agent tools on ch2 with scripted Claude: RC, IC, IV, holding, spontaneous; restores
% BOTH CHANNELS, any headstage (changes output gains only):
testMultiClampChannels    % two channels in one session; ch2 on AI2/AI3; 4-AI recording;
                          % channel 2 change found by telegraph
```

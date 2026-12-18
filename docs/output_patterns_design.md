# Output patterns: design (built 2026-12-18)

Choices so far:
- Amplifier commands are entered in mV or pA depending on the mode.
- Patterns can drive amplifier commands, other AOs and digital lines.
- Delivery is through full protocol sequences.
- A train can step its amplitude from pulse to pulse.

## 1. Building blocks

**Train**: one row in the editor.

| Field | Meaning |
|---|---|
| delay | ms from sweep start to the first pulse |
| number | pulses |
| period | ms from one pulse onset to the next (shown as Hz alongside) |
| width | ms per pulse; must be under the period |
| amplitude | of the first pulse, in the pattern's units |
| step | added to the amplitude at each later pulse: −100, −75, −50 pA with step 25 |
| shape | square, ramp up (0 → amplitude over the width) or ramp down (amplitude → 0) |

**Pattern**: a named sum of trains.
- Units: `mV` or `pA` (amplifier command), `V` (other AO), or `TTL` (digital).
- Analog patterns add their trains, so a step plus a train on top works.
- Digital patterns OR their trains together; amplitude, step and ramps don't apply.
- Baseline: the level between pulses (analog only), usually 0. It is added to the
  amplifier's own holding.
- Length: from the trains (last pulse + 10 ms), or set explicitly.
- The editor previews the sum, with each train outlined, and shows the length and peak.

## 2. Outputs

Outputs are named and come from the rig settings, so patterns refer to names, not lines:

| Output | Line | Units | Conversion at play time |
|---|---|---|---|
| ch1 command | AO0 | mV in VC, pA in IC | ÷ command sensitivity (telegraph, else settings) |
| ch2 command | AO1 | mV in VC, pA in IC | same |
| stim 1 | AO2 | V (or mA etc. with a scale) | ÷ scale |
| laser | port0/line1 | TTL | 0 / 1 |

The Settings tab gets a second table, **Other outputs** (name, line, units, scale), for the
AO and digital lines that aren't amplifier commands. Amplifier commands come from the
existing channel rows.

**Mode check:** an `mV` pattern refuses to play on a channel in current clamp, and a `pA`
pattern refuses in voltage clamp. Each play logs the mode and sensitivity it used.

## 3. Sweeps and protocols

**Sweep**: the patterns that start together, one per output. For example, ch1 command gets
"−70 to −10 mV steps", stim 1 gets "single 0.2 ms", and laser gets "none". The sweep is as
long as its longest pattern; unassigned outputs stay at their idle value.

**Protocol**: an ordered list of steps, each a sweep with:
- `repeats`: how many times to play it;
- `interval`: s from one sweep start to the next;
- optional **per-repeat change**: one field of one train (amplitude, width, number or
  delay) changes by a fixed step on each repeat. This builds families such as an I-V
  (−100 to +50 pA in 25 pA steps) or an F-I curve without writing out each sweep.

Example protocol "cell intake":
1. Sweep "IV family", 7 repeats, every 5 s, ch1 amplitude from −100 pA in steps of +25.
2. Sweep "paired pulse 50 ms", 10 repeats, every 10 s.

Running a protocol:
- It needs a recording in progress, since sweeps are logged against it.
- Sweeps go out through `EPStimulator` on a timer.
- Each sweep is logged as a `stim` event with the protocol, step, repeat and the actual
  values.
- Set a marker line to get sample-exact onsets.
- Stop aborts after the current sweep, and pausing is possible.

## 4. Files

One library JSON holds the patterns, sweeps and protocols (default
`config/protocols.json`, untracked like `rig.json`), with Load / Save as, just like the
rig settings. Patterns refer to outputs by name, so the same library works on a rig whose
lines differ.

## 5. Window

A **Protocols** tab in `EPRig` with three linked editors:

1. **Patterns**: the list on the left; the trains table and units in the middle; the
   preview on the right.
2. **Sweeps**: a grid of outputs × pattern dropdowns, with a preview of all outputs
   stacked.
3. **Protocols**: a list of steps (sweep, repeats, interval, per-repeat change), with
   **Run / Pause / Stop** and progress ("step 1, sweep 4 of 7, next in 3.2 s").

The Record tab gets a **Protocol** dropdown and Run button, so a protocol can start
without leaving the chart.

## Open questions, as built

1. Sweep-level offset: not added. A pattern's baseline already sets a level for its whole
   sweep on top of the holding.
2. Amplifier settings between steps: manual. Each sweep is checked against the mode the
   amplifier is in, and a protocol whose pattern doesn't fit refuses to start.
3. Per-repeat change: one field of one train per step.

Code: `EPPattern`, `EPLibrary`, `EPProtocolRunner`, `ProtocolsPanel`, `rigOutputs`; tests
`testPatterns`, `testProtocolsPanel`, `testProtocolHardware`.

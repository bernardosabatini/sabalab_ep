# Smart buttons: design (IV built 2026-12-18)

A smart button runs an experiment that adapts to the cell.
1. It measures the cell first.
2. It plans the stimulus from those measurements.
3. It analyses each sweep as it arrives and decides the next one.
4. It stops when the question is answered.

Ordinary protocols are fixed lists of sweeps. A smart button computes its sweeps
while it runs, so the user only states the goal, such as "IV in 10 mV steps".

## 1. The IV button (current clamp)

**Goal:** step the membrane from about −110 mV up through spike threshold to
full spiking, with each subthreshold step moving Vm by about the voltage the user
asks for.

**User inputs** (on the Record tab, per channel):

| Input | Default | Meaning |
|---|---|---|
| mV per step | 10 | the target voltage change between subthreshold sweeps |
| Lowest Vm | −110 mV | where the family starts |
| Step length | 500 ms | current-step duration |
| Interval | 3 s | from one sweep onset to the next |
| Max current | ±1 nA | hard limit; no sweep goes beyond it |

### 1.1 Measure the cell

- **Recent RC check:** if one ran in current clamp on this channel within the
  last 30 s, use its Vrest, Rin and tau.
- **Otherwise, a probe:** five −20 pA, 100 ms pulses, averaged and analysed like
  the RC check, giving Vrest, Rin, tau and Cm.
  - If the response is under 2 mV, the probe doubles the current and tries again,
    up to −200 pA.
- **Sanity checks, which stop the run with a message:**
  - the channel isn't in current clamp (I = 0 counts as not);
  - Vrest is above −40 mV (an unhealthy cell, or the bridge or bias is wrong);
  - Rin is under 20 MΩ or over 5 GΩ (no cell, or a seal only).

### 1.2 Plan the current steps

- **Current per step:** ΔI = (mV per step) / Rin, rounded to a convenient value
  (1, 2, 2.5 or 5 × 10ⁿ pA).
  - Example: Rin 200 MΩ and 10 mV steps give 50 pA.
- **First sweep:** I₁ = (Lowest Vm − Vrest) / Rin, rounded to a multiple of ΔI.
  - Example: Vrest −70 mV and Rin 200 MΩ give −200 pA.
- **Bias stays as it is:** steps are added on top of whatever holding current is
  set on the amplifier. The button never changes amplifier settings.

### 1.3 Adapt as it goes

Each sweep is analysed as soon as its data arrive. Sweeps are aligned on the
command readout (the secondary output, membrane current in current clamp), as
the RC check does. Per sweep it measures:
- baseline Vm;
- steady-state Vm (last 20% of the step);
- the sag peak (the extreme Vm in the step's first 150 ms) and the sag ratio;
- spike count, first-spike latency, threshold (where dV/dt passes 20 mV/ms),
  peak, and half-width;
- rebound spikes after the step.

It decides the next sweep in three phases:

1. **Reach the bottom.** If the first sweep stops more than half a step short of
   the lowest Vm, it adds a more negative sweep first. Hyperpolarized cells often
   rectify, so the same current moves Vm less there.
2. **Climb, subthreshold.** Steps go up from the bottom. The local slope from the
   last two sweeps, ΔVss/ΔI, re-scales the next ΔI to keep about the requested mV
   per step, kept within 0.5–2× of the planned ΔI. This keeps the voltage spacing
   even through rectification and near threshold.
3. **Climb, spiking.** At the first sweep with a spike, rheobase lies between that
   current and the one before.
   - Optionally, two extra sweeps narrow it to a quarter of the step.
   - From there, ΔI stays fixed; voltage steps no longer mean anything once the
     cell fires.

**It stops at the first of these** ("full spiking"):
- the spike count hasn't risen for 2 sweeps in a row after its maximum;
- the count falls 30% below the maximum, or spike peaks fall below −10 mV
  (depolarization block);
- 10 spiking sweeps;
- the next current would pass the max current.

A typical cell takes about 15 sweeps, about 45 s at a 3 s interval. Stop ends it
after the current sweep.

### 1.4 What the user sees and what is saved

**Results window**, updating live:
- traces overlaid and colored by current;
- the I–V plot: steady state and sag peak against current;
- the f–I plot;
- a summary table: Vrest, Rin at rest, tau, Cm, sag ratio near −110 mV,
  rheobase, threshold, first spike's amplitude and half-width, maximum rate, and
  adaptation (last ISI over first ISI at the maximum).

**In the recording:**
- `smart iv` events: a start event with the measurements and the plan, one event
  per sweep with its current and results, and an end event with the summary and
  why it stopped;
- a summary file next to the data, `<recording>_iv<N>.json`, plus a PNG of the
  results window.

The button needs a running recording, like protocols. The RC check pauses while
it runs.

## 2. Shared machinery

All smart buttons share an `EPSmartRun` base class with one loop:

```
measure()  →  loop { next = decide(results);  if done, break;  play(next);  r = analyse(sweep) }  →  summarize()
```

- **Playing:** each sweep is built as an `EPPattern` on the fly and played with
  `EPStimulator`, the same way protocols play.
- **Grabbing the data:** the ring buffer and readout alignment move out of
  `EPRCCheck` into a shared helper, `EPSweepGrabber`. It hands back each sweep,
  aligned to a fraction of a sample, once its data have arrived.
- **Each button** supplies only `measure`, `decide`, `analyse` and `summarize`,
  plus its inputs and results window.
- **Spike detection** goes in a plain function, `detectSpikes(v, fs)`. It can be
  tested offline on saved recordings.

## 3. Other smart buttons this supports

Listed so the base class fits them; building them is a later step.

| Button | Mode | What it does |
|---|---|---|
| Rheobase & AP shape | IC | Short 3 ms pulses, bisecting the current to the spike threshold; gives AP threshold, amplitude, half-width and AHP. |
| VC IV | VC | Voltage steps from −110 mV to about +40 mV in the user's mV per step, with P/4 leak subtraction. Gives peak inward and steady outward currents against V. Warns when Rs × I would put the voltage error over 5 mV. |
| Set Vm | IC | Finds the bias current that holds Vm at a target. This one changes an amplifier setting (holding), so it asks first. |
| Synaptic input–output | VC or IC | Steps a stimulator output's intensity until the response saturates; reports threshold and half-max intensity. |

## 4. Decisions

Built as drafted (2026-12-18):
1. The IV refuses when the channel is not in current clamp; it never switches the amplifier.
2. It needs a running recording, like protocols.
3. Rheobase refinement (two bisecting sweeps) is on by default.
4. 500 ms steps every 3 s by default; `StepMs` and `Interval` change them from a script.

Changes made while building:
- An RC check is reused only if its pulse was at least 5 tau long. The scope's 10 ms
  pulse is too short for most cells in current clamp, and gave a third of the true Rin
  on the model cell.
- The first sweep re-plans the step when the cell turns out more resistive than
  measured. If it overshot −110 mV, the climb starts where −110 mV should be. A cell
  that looks less resistive there is only rectifying, so the step is kept.
- The subthreshold slope comes from the two sweeps nearest the current point, and an
  already-played sweep inside the next step is used as that point, so the voltage
  spacing stays even.
- A plateau needs at least 4 spiking sweeps. A count drop must be 30% and at least 2
  spikes, so small counts (1, 1) or (3, 2) don't stop the run.

# Experiment agent: design (built 2026-12-19)

The user types a goal in plain English, for example:

> Run a series of experiments to characterize the active and passive properties of
> this cell and of its spontaneous inputs.

Claude turns the goal into a plan and runs it on the rig. It uses the rig's own
tested tools (RC check, Smart IV, spontaneous recording, …). It reads each result,
decides the next step, and ends with a report.

Claude never drives the hardware directly: it only asks MATLAB to run a named tool
with arguments. MATLAB checks every request against hard limits before running it.

## 1. What the user sees

A new **Agent** tab in `EPRig`:

| Area | Contents |
|---|---|
| Context | Cell type and prep, internal solution, bath and drugs, temperature. These are free-text fields, saved with the rig settings and sent with every goal. |
| Goal | A text box and an **Ask** button. |
| Plan | Claude's numbered plan, with the time and amplifier changes each step needs. **Approve plan** or **Revise** (with a comment). |
| Log | One line per step: what ran, the key numbers, Claude's reason for the next step. |
| Approvals | A prompt that appears when a step needs the user's OK (section 4). |
| Controls | **Pause** (after the current step), **Stop** (abort now), elapsed time, API cost so far. |
| Report | The final report, with figures, once the run ends. |

A recording must be running, as for protocols and the Smart IV. The agent works on
one channel at a time, chosen on the tab.

### Example run

1. **Check the cell:** RC check in VC at −70 mV: Rs, Rm, Cm, Ihold. Stop if Rs > 25 MΩ
   or Ihold < −200 pA, unless the user says go on.
2. **Passive properties:** switch to IC (approval). RC check with a long pulse: Vrest,
   Rin, tau, sag.
3. **Active properties:** Smart IV in 10 mV steps. If rheobase is uncertain or the
   cell adapts strongly, Claude adds follow-ups: a finer rheobase, 1 s steps.
4. **Spontaneous excitatory inputs:** back to VC at −70 mV (approval). Record 60 s,
   detect events; record longer if there are fewer than 50.
5. **Spontaneous inhibitory inputs:** hold at 0 mV (approval), or wherever the
   internal solution puts the reversal potentials. Record and detect as in step 4.
6. **Report:** Claude restores the starting mode and holding, then writes the report.

Claude picks steps 4 and 5 from the context. With a K-gluconate internal, holding at
0 mV is noisy and IPSCs are outward and small, so it may choose a different holding,
or report only sEPSCs and say why.

## 2. Architecture

```
EPRig (Agent tab)
  └─ EPAgent: conversation, tool loop, limits, log, report
       ├─ EPClaudeClient: HTTPS to the Claude Messages API, non-blocking
       └─ tools → EPRig / EPSmartRun subclasses / MultiClamp700B
```

- **The loop runs in MATLAB:** a manual tool-use loop on the Messages API (there is no
  MATLAB SDK, so it is raw HTTPS with JSON).
  1. MATLAB sends the conversation and the tool list.
  2. Claude answers with text and tool calls.
  3. MATLAB runs the tools, one at a time, and sends back short JSON results.
  4. This repeats until Claude ends the run.
- **Nothing may block acquisition:** an API call can take 5–60 s, and the DAQ callbacks
  must keep running.
  - `EPClaudeClient` uses .NET `System.Net.Http.HttpClient.PostAsync` (MATLAB already
    loads .NET for the MultiClamp). A timer checks `Task.IsCompleted` every 0.1 s.
  - The fallback is `curl.exe`, which ships with Windows, started through
    `System.Diagnostics.Process` and polled the same way.
- **Tools are asynchronous too:** each tool starts a run (an `EPSmartRun` subclass, an
  RC check, a timed recording), and `EPAgent` sends its result when the run's
  `UpdateFcn` reports it finished. That is the same pattern the Smart IV uses with
  `EPRig`.
- **One state machine:** `EPAgent.State` is one of idle, planning, awaitingApproval,
  thinking, runningTool, paused, stopping or done. Pause, Stop and the approvals act
  on it from the GUI.

### 2.1 API settings

| Setting | Value |
|---|---|
| Model | `claude-opus-5-5` |
| Thinking | adaptive; effort `high` for the plan, `medium` for each step after it (set explicitly; the default is `medium`) |
| `max_tokens` | 16000, non-streaming |
| Tools | `strict: true` JSON schemas, `tool_choice: auto` (forced tool use is not allowed on this model) |
| Caching | `cache_control` on the system prompt and the tool list, which are the same every turn |
| Refusals | server-side fallback: beta `server-side-fallback-2026-07-01`, `fallbacks: "default"`; check `stop_reason` before reading content |
| Errors | retry 429, 529 and 5xx with backoff (no SDK here to do it); after 3 failures, pause and tell the user. A failed API call never stops the recording. |

- **Status messages:** status Claude should know between turns, such as "the user
  paused for 5 min" or "Rs rose to 30 MΩ", goes in as a mid-conversation
  `role: "system"` message, which keeps the cache.
- **The API key** never goes into the repo or the settings JSON.
  - `EPClaudeClient` reads the `ANTHROPIC_API_KEY` environment variable, or MATLAB's
    secret store (`getSecret("anthropic")`, R2024a and later).
  - An alternative is a Console sign-in with `ant auth login` on the rig PC. MATLAB
    then gets a short-lived token from `ant auth print-credentials --access-token`.

### 2.2 What leaves the rig

- **Sent:** the context fields, the goal, the tool results (numbers and short text), and
  Claude's own messages.
- **Not sent:** raw traces. Figures are not sent either at first.
- **Later option:** a small PNG of a key figure (an IV family, an event average) for
  Claude to look at, behind a setting.

## 3. Tools

Every tool returns a compact JSON summary, a few hundred tokens at most, plus
`warnings` and the time it took. Each starts by checking cell health (section 4.2).

| Tool | Arguments (limits enforced in MATLAB) | Returns | Exists? |
|---|---|---|---|
| `get_state` | none | mode, holding, gains, recording time, last RC result, elapsed and budget left, approvals granted | parts exist |
| `rc_check` | `pulses` 5–50; `pulse_ms` 10–200 (IC needs ≥ 5·tau) | VC: Rs, Rm, Cm, Ihold. IC: Vrest, Rin, tau, Cm, sag | yes (`EPRCCheck`, needs a one-shot mode) |
| `set_mode` | `mode` VC or IC | new mode, Vm or I after 1 s | `MultiClamp700B.setMode`; needs approval |
| `set_holding` | VC −100…+20 mV; IC −300…+300 pA; `enable` | new holding, Ihold or Vm after settling | `setHolding`; needs approval |
| `run_smart_iv` | `step_mv` 2–50, `step_ms` 100–2000, `interval_s` 1–10, `max_pa` ≤ 1500 | the `EPSmartIV` summary (no traces) | yes |
| `record_spontaneous` | `seconds` 10–600, `sign` inward/outward/both | event count, frequency, amplitude median/IQR, 10–90% rise, decay tau, charge, noise RMS, detection threshold, holding drift | new: `EPSmartSpont` |
| `run_protocol` | `name` from the protocol library | sweep count, duration, the measurements the protocol defines | yes (`EPProtocolRunner`); amplitudes checked against limits |
| `wait` | `seconds` 1–300, `reason` | state after waiting | new, trivial |
| `add_note` | `text` | — | yes (`EPRig.addNote`) |
| `ask_user` | `question`, up to 4 choices | the user's answer | new (GUI prompt) |
| `finish` | `report` (Markdown), `figures` (names of figures to include) | — | new |

- **Not available as tools:** raw output waveforms, gains, filters, bridge balance and
  capacitance compensation. Claude can suggest changes to them in its text; the user
  makes them.
- **Adding a tool later** means one MATLAB function plus one schema entry. Candidates:
  VC IV, rheobase and AP shape, set Vm, and synaptic input–output (all listed in
  [smart_buttons_design.md](smart_buttons_design.md)).

### 3.1 New analysis: spontaneous events (`EPSmartSpont`)

1. Record for `seconds` in the current mode and holding, through `EPSweepGrabber` (one
   long segment).
2. Find events by template matching: a scaled template (rise 0.5 ms, decay 5 ms,
   refined from the first pass's average event) slides along the trace, and the
   detection criterion threshold is set from the noise. Plain derivative or amplitude
   thresholds are the fallback.
3. For each event, measure amplitude from a local baseline, 10–90% rise, decay (single
   exponential on the average and on each event), charge, and the inter-event interval.
4. Report frequency, distributions (median, IQR), the average event, noise RMS, and the
   fraction of overlapping events. A results window shows the trace with events
   marked, the average event, and the histograms.

`detectEvents(y, fs, ...)` is a plain function, tested offline like `detectSpikes`.

## 4. Safety

The limits live in MATLAB, not in the prompt. A request outside them returns an error
result to Claude and is never run.

### 4.1 Approvals

- **When the user's OK is needed:** before any amplifier change (mode, holding), shown
  as "Claude wants to switch channel 2 to current clamp: Approve / Refuse".
- **Approving ahead:** when the user approves the plan, they can tick "approve the
  amplifier changes listed in this plan". Only those changes, on that channel and in
  that order, then skip the prompt. Anything not in the plan still asks.
- **Refusals:** a refused request goes back to Claude as a result ("the user refused:
  …"), so Claude can adapt.
- **Cleanup at the end:** the agent restores the starting mode and holding, on Stop
  too. That restore needs no approval.

### 4.2 Health checks

Before and after each tool, and every 30 s during long ones, an RC check (or the
running RC check) compares against the start:

| Check | Action |
|---|---|
| Rs up > 50% or > 30 MΩ | pause, ask the user |
| VC Ihold below −300 pA at −70 mV, or IC Vrest above −40 mV | pause, ask the user |
| No cell (Rt > 5 GΩ or < 20 MΩ) | stop, restore, report |
| Recording stopped | stop |

Each result goes to Claude as a system message, so the report can say what happened.

### 4.3 Budgets

- **Wall-clock limit:** 30 min by default, set per run.
- **Tool-call and API-cost limits:** at most 60 tool calls and a set dollar amount per
  run.
- **Near a limit:** Claude is told and asked to finish. Past it, the run stops.

## 5. What is saved

Next to the data file, as `<file>_agentN.*`:

- **`.md` and `.html` report:** Claude's text, a table of every measurement with the
  tool that made it, and the figures (PNG).
- **`.json` log:** every API request and response, every tool call with its arguments
  and result, approvals, warnings and costs. This is the audit trail.
- **Recording events:** `agent start`, one per tool start and end (aligned like the
  Smart IV's), approvals, and `agent end`. `readEPEvents` shows them with the data.

## 6. System prompt (outline)

1. The role: an electrophysiologist running a whole-cell experiment through these
   tools, on a live cell whose time is limited.
2. The rig: channels, modes, limits, what each tool measures and how long it takes.
3. The context fields and the goal.
4. The rules:
   - plan first;
   - prefer the shortest experiments that answer the goal;
   - check health before believing results;
   - say when a result is suspect;
   - never invent numbers, so every number in the report must come from a tool result.
5. The report format: summary first, then each property with its value, n, and the
   tool that measured it; then caveats and suggested next experiments.

## 7. Testing

1. **Offline, no network:** a fake `EPClaudeClient` replays a scripted conversation
   against a simulated rig (the Smart IV's model neuron, plus synaptic events added
   as Poisson-timed, alpha-shaped currents). This tests the loop, limits, approvals,
   Pause and Stop, and the log.
2. **Event detection offline:** synthetic traces with known events at several
   signal-to-noise levels; check detection rate and false positives against the truth.
3. **Live API, simulated rig:** the real goal on a simulated cell; check the plan, the
   number of calls, the cost, and that every number in the report is in the log.
4. **Model cell on channel 2:** amplifier changes, restores, and alignment (no spikes
   or events, so a short run).
5. **A real cell,** with the user watching.

## 8. Build order

1. `EPClaudeClient` (non-blocking HTTPS, retries, cost tracking) and its offline fake.
2. `EPAgent` loop, tool registry, limits, approvals, log; the Agent tab.
3. Tool wrappers around existing pieces: `get_state`, `rc_check` (one-shot), `set_mode`,
   `set_holding`, `run_smart_iv`, `run_protocol`, `add_note`, `wait`, `ask_user`,
   `finish`.
4. `detectEvents` and `EPSmartSpont`, with their window.
5. Report writer.
6. Tests in order of section 7.

## 9. Open decisions

1. **Where it runs:** inside the rig program (this design), or from Claude Code driving
   MATLAB. The tools and limits would be the same either way.
2. **API access:** an Anthropic API account (console.anthropic.com, separate from
   claude.ai) and internet on the rig PC.
3. **Approvals:** prompt for each amplifier change, or allow "approve the plan's
   changes" (drafted as allowed).
4. **The default "characterize" plan:** are the steps in section 1 the ones you want,
   and are the health thresholds in 4.2 right for your cells?
5. **Spontaneous events:** the holding potentials, minimum event count, and recording
   length to aim for, and whether a drug step (TTX for minis, blockers to separate
   E from I) belongs in a plan. Drug steps would be `ask_user` prompts, since the
   rig doesn't control perfusion.
6. **Budgets:** the default time limit and the dollar limit per run.

## 10. As built (2026-12-19)

Built as drafted, inside the rig program: `EPAgent` (loop), `EPClaudeClient` (HTTPS),
`EPAgentRig` (tools on the rig), `EPAgentSim` (simulated cell), `EPSpontRecorder`,
`detectEvents` and `analyzeSpont` (events), `agentReport` (report), the Agent tab in `EPRig`.
Decisions taken on the open points:
1. Inside the rig program.
2. The API key comes from `ANTHROPIC_API_KEY`, MATLAB's secret store, or an `ant auth login`
   sign-in, in that order. The tab says which, or that none was found.
3. "Approve with its amplifier changes" is allowed. Pre-approved changes must come in the
   plan's order; anything else asks.
4. The default plan is Claude's choice from the goal and context; the system prompt asks for
   the shortest set of experiments that answers the goal. Health thresholds as in 4.2.
5. Holding potentials come from the context (internal solution); drug steps are `ask_user`.
6. Defaults: 30 min, 60 tool calls, US$5.

Changes made while building:
- The plan is a tool, `propose_plan`, whose answer is the user's approval or revision: that
  keeps the plan structured, so its amplifier changes can be pre-approved.
- Tool schemas are strict, without numeric bounds; the bounds are in the descriptions and
  enforced in MATLAB, which returns an error result for a call outside them.
- The assistant's content is sent back exactly as received (`jsonSplit` cuts it out of the
  response text), because `jsondecode`/`jsonencode` would change it (one-element arrays,
  number formats) and thinking blocks must come back unchanged.
- The context is kept in MATLAB preferences (`getpref("sabalab_ep", "agentContext")`), not
  in the rig settings JSON, so it survives a settings change.
- The IC `rc_check` reports no sag (the Smart IV does). It flags a pulse shorter than
  5 tau, since Rin is then underestimated.
- `EPRCCheck` keeps enough data for long bursts (a 150 ms × 5-pulse IC check is 2.25 s).
- On Stop the report is written from the tool results, without Claude's text.

Tested: offline with a scripted Claude on the simulated cell (`testAgent`, `testAgentRig`:
plan gate, pre-approved and unplanned changes, parallel calls, health stop, budget, refusal,
user stop, report), and every real tool on channel 2's model cell (`testAgentHardware`).
Not yet tested: the live API (no key on the rig PC yet), and a real cell.

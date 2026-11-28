# Architecture and the diagnostic engine

Measurement, analysis, presentation and storage are separate layers. One data model, the
**session**, sits between them, and one analysis result, the **model**, feeds every view.

```text
 game events / OnUpdate
          |
   Profiler/Profiler.lua  ---- Profiler/Deep.lua, Messages.lua      (measurement)
          |  writes
          v
   Core/Session.lua  <----------------------------------+           (the data model)
          |  read by                                      |
   Diagnostics/*.lua  (Spikes, Cpu, Memory, Network, Errors)         (analysis, pure)
          |
   Diagnostics/Model.lua  -> rows (the single diagnostic model)
          |                         |
   UI/*.lua (view model, graph)     Export/Report.lua -> SavedVariables -> Exporter/
          |
   Storage/Store.lua, Series.lua                                      (persistence, bounded)
```

Analysis modules take plain numbers and arrays and call no game function, so the test suite
drives them directly. The profiler and the interface are the only layers that touch the client.

## Measurement: one backend

`Profiler.lua` owns one hidden driver frame, one frame handler and a once-a-second sampler. The
three modes only change which parts of the second step run:

| Step | Monitor | Profile | Deep |
|------|:------:|:-------:|:----:|
| Frame time, baseline, incident detection, collection detection (every frame) | yes | yes | yes |
| Latency, bandwidth, total memory, allocation rate (every second) | yes | yes | yes |
| Per-addon CPU (every second) and memory (every 5 s, and once after a collection) | | yes | yes |
| Addon message counts | | yes | yes |
| Frame scan (5 s), event capture, global function scan (10 s), script hooks | | | yes |

- **No duplicate hooks.** The driver frame, the error handler wrapper, the `SendAddonMessage`
  wrapper and every `HookScript` are installed once and guarded (`hooked[frame]`, `installed`).
  Each hook body begins with an `active` check, so after stop they do nothing; hooks that cannot be
  removed until reload are simply inert.
- **Pause** hides the driver (no `OnUpdate` runs), and time spent paused is not session time.
- **Self-measurement.** Each frame step is timed with `debugprofilestop()` (relative reads, negative
  deltas discarded) and added to `session.overhead`.
- **Allocation.** The frame step allocates nothing in the steady state (tested). The second step pushes
  one row of numbers; incident detection allocates one table per incident.

## Frame-time spike detector (`Spikes.lua`)

Fed one frame duration (ms) at a time. A rolling baseline is an exponential average whose input is
clamped to 1.5x the current baseline, so a spike cannot pull the baseline up and hide the next one.
A frame is affected at a level only if it passes both an absolute limit and a multiple of the baseline:

| Level | Frame time | and baseline multiple |
|-------|-----------|-----------------------|
| Moderate | > 33.3 ms | >= 2.0x |
| High | > 50 ms | >= 1.75x |
| Severe | > 100 ms | >= 1.5x |
| Freeze | > 250 ms | (always) |

So a steady 18 fps session (55 ms every frame) produces no incidents. Consecutive affected frames, with
less than 250 ms of normal frames between them, are one incident. Each records time, peak, duration,
baseline fps, fps before (mean of the 30 preceding frames) and after (the 30 following), combat state,
latency and its age, Lua memory, whether a collection ran inside or within a second, recent events (Deep)
and **contributors**. Thresholds are configurable (Settings). Storage is capped (500); when full, the
least severe incident makes room for a more severe one, and the number dropped is reported.

**Attribution, in order of strength** (never invented): `tick` = `C_AddOnProfiler` LastTime per addon
for the tick (measured); `second` = the busiest addons in the second containing the incident (likely;
labelled as a whole second); `none` = profiling was not on.

## Sustained CPU (`Cpu.lua`)

Per addon, from one-second samples of Lua milliseconds: average, median, p95, p99, peak, total, share of
the frame budget (`ms per frame / frame ms`), share of measured Lua CPU, trend (first third against last
third), and a shape: *sustained*, *infrequent* (p99 >= 5x median and >= 20 ms), or idle. Kinds: game
(`Blizzard_*`), library (`!`, `Lib*`, `Ace*`), self, addon. Nested time is not double counted:
`GetAddOnCPUUsage` counts each function once for its owner, `GetFrameCPUUsage(frame, false)` and
`GetFunctionCPUUsage(fn, false)` are exclusive, and `Cpu.exclusive` converts inclusive trees (exclusive
times sum to the roots' inclusive time).

## Memory (`Memory.lua`)

A *retained reading* is memory read just after a collection. A suspected leak needs retained growth
across many collections: at least 6 readings after start-up (120 s), spanning 180 s, slope >= 10 KB/min,
growth >= 100 KB, 75% of steps rising, r-squared >= 0.6 and no plateau. The confidence is **Likely** at
best (a slow cache looks the same) and **Inconclusive** when the evidence is thin. A plateau is a
*cache*; flat memory is *stable* even if large (*high but stable*); growth inside start-up is *init*.
High allocation with flat retained memory is *churn*. A collection is only ever forced by the user.

## Network (`Network.lua`)

Latency is stored only when `GetNetStats` returns a different value (the client refreshes it rarely);
the age of the reading is kept. Findings are **measured** (high, unstable, spikes), **likely**
(stable latency with local loss; latency spikes near incidents, worded as correlation) or
**inconclusive** (high latency with stable frames; insufficient data). Addon message counts store
counts and byte sizes only.

## Errors (`Errors.lua`)

Wraps the existing error handler (chained, installed once, re-entry guarded, inert when stopped).
Messages are sanitised, deduplicated, capped at 100 distinct, and spam is a rate (>= 30 per minute).

## The model (`Model.lua`)

`Model.Analyze(session)` returns rows. A row has `source, issue, category, severity (0 green / 1 amber /
2 red), confidence, score, impact, trend, evidence[], action, scope, combat, incidents[]`. The window's
table, the troubleshooter, the widget, the history view, session comparison and the report all read these
rows. `Model.Findings` (severity >= 1) *is* the troubleshooter. Ranking is severity, then score.

## Storage

`Series` is a columnar, bounded time series: 2 hours of one-second rows, folded into 10 s buckets, then
pair-merged past 12 hours; folding keeps the worst of each bucket. `Store` versions `EqDebugDB`
(`schema`, migrations run in order, a newer schema is left untouched), packs sessions (series thinned to
1800 rows, incidents whole), applies retention (default 10 sessions) and stores each session's analysed
rows with it, so the exporter needs no Lua.

## Interface

`ViewModel` (filter, search, sort, flatten) and `GraphData` (windows, columns, scales) are pure. The
window uses a fixed pool of row frames and a pool of textures; no ScrollFrame (scrolling changes which data a
fixed set of rows shows). Handlers use `this` and `arg1`, which 1.12 sets for every script.

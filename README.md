# EqDebug

A performance profiler and troubleshooter for World of Warcraft **1.12.1** (built for
OctoWoW). It answers the questions a player actually has:

- What is making my FPS drop, and what causes the sudden stutters?
- Which addons use the most CPU, leak memory, or create garbage?
- Is it my client, my addons, my connection, or possibly the server?
- What can I do about it?

It leads with **findings and actions** (a ranked list with a severity, a confidence and a
next step), not raw statistics, and it can export a diagnostic ZIP to share.

EqDebug is built on [shagu/pfDebug](https://github.com/shagu/pfDebug) and
[brues-code/pfDebug](https://github.com/brues-code/pfDebug) (both MIT). See
[Upstream attribution](#upstream-attribution).

> **Status:** pre-release (`1.0.0`), under review. It has been tested against a **mocked** 1.12 client
> (see [Docs/TESTING.md](Docs/TESTING.md)). **It has not yet been run in the game.**
> [Remaining in-game validation](#features-that-need-in-game-validation) is listed below.

## Install

1. Download `EqDebug.zip` from a release (or build it: `python Scripts/package.py`).
2. Extract it into `World of Warcraft/Interface/AddOns/`. The archive's top-level folder is
   `EqDebug`, so you end up with `Interface/AddOns/EqDebug/EqDebug.toc`.
3. Start the game. Type `/eqd`.

The repository root is the addon, so `EqDebug.toc` is at the top of a clone or a "Download ZIP" too: a
GitHub-based addon manager (EqUpdater and others) that unpacks the repository into `AddOns/EqDebug` gets a
working install. The extra folders (`Docs`, `Tests`, `Scripts`, `Exporter`) are ignored by the game. The release
archive carries only the files the addon needs. Do not unpack a clone into `AddOns/EqDebug/EqDebug/`.

For per-addon CPU and memory, install [ClassicAPI](https://github.com/brues-code/ClassicAPI)
(see [ClassicAPI](#classicapi)). Without it EqDebug still works in Monitor mode.

## Screenshots

No in-game screenshots exist yet because the addon has not been run in a game client. They
will be added after the first in-game session. The icon set used by the interface is in
[Docs/img/icons.png](Docs/img/icons.png).

## Supported clients

| Client | Support |
|--------|---------|
| Vanilla 1.12.1 (OctoWoW) with ClassicAPI | Full: all three modes |
| Vanilla 1.12.1 without ClassicAPI | Monitor mode: frame time, latency, total Lua memory, collections, errors |
| Other versions | Not targeted; nothing is assumed from Retail or Classic Era |

All Lua is written for Lua 5.0 (no `...` expressions, `#`, `%`, `select`, `string.match`) so it
loads on a stock client. `Scripts/lint_lua50.py` enforces that, because the test suite runs on
LuaJIT, which would accept all of it. **Metrics a client cannot provide are shown as unavailable,
never as zero.** `/eqd status` lists what your client supports.

## ClassicAPI

[ClassicAPI](https://github.com/brues-code/ClassicAPI) adds the profiling functions the 1.12
client lacks. EqDebug detects them at load and never assumes them.

| Feature | Needs |
|---------|-------|
| Frame time, latency, total Lua memory, collections, errors | nothing (stock client) |
| Per-addon memory | ClassicAPI (`UpdateAddOnMemoryUsage`) |
| Per-addon CPU, exact | ClassicAPI **and** `scriptProfile=1` (applied at UI load, so a reload) |
| Per-addon CPU, estimated, and per-tick spike attribution | ClassicAPI `C_AddOnProfiler` (always on, no reload) |
| Frame, event and function CPU | ClassicAPI and `scriptProfile=1` |
| Allocation per script | ClassicAPI script hooks |
| Ownership of frames, functions, tables | ClassicAPI `_classicapi_GcTagOf` |

ClassicAPI is GPL-3.0. EqDebug only calls its documented API at run time and ships none of its code.

## Recording modes

| Mode | Collects | Overhead | Needs |
|------|----------|----------|-------|
| **Monitor** (default) | FPS, frame time, latency, total Lua memory, incidents, errors | very low | nothing |
| **Profile** | + per-addon CPU and memory, allocation, addon message counts, improved attribution | low to moderate | ClassicAPI |
| **Deep Scan** | + frame, event and function attribution, allocation per script | moderate to high | ClassicAPI, scriptProfile |

The active mode is shown in the header; its tooltip explains the cost. Changing mode never reloads by
itself: if CPU times need `scriptProfile`, EqDebug asks first. Deep Scan's script hooks cannot be
removed until a reload, so they are installed once and switched off by a flag: stopping a recording
or leaving Deep Scan stops all collection and reporting, and the hooks do nothing. **Turn profiling
off** (Settings, or `/eqd profile off`) returns to Monitor mode and offers the reload that removes the
profiler's own cost.

## The window

`/eqd` opens one window with: header (recording indicator, mode, settings, close), live stats
(FPS, latency, memory, spikes), an interactive timeline, filters, a results table
(**Source / Issue / Impact / Trend**) and a toolbar of icons
(record, pause, stop, reset, troubleshoot, history, export; plus one-off garbage collection and save).
It is draggable and resizable and remembers its size and position.

- **Timeline**: toggle FPS, frame time, latency, Lua CPU, memory, allocation, collections and errors
  (up to four panels, each with its own scale). Ranges 1m / 5m / 15m / 30m / 1h / All. Hover for values, click an
  incident marker to inspect it, combat is marked, manual collections are marked. Long recordings are
  folded so the **worst** value of each column survives: a single spike never disappears.
- **Results**: click a row to expand the evidence and the next step. Right-click a row for that addon's
  profile (Overview, Frames, Events, Functions and globals, Incidents, Recommendations).
- **Widget**: `FPS | ms | MB` with a recording dot; tooltip with the top CPU and allocation addons and
  recent incidents. Click to open, right-click to lock or hide, drag to move.

## Diagnostic filters

Categories: **All, FPS Spikes, FPS Loss, Network, Memory Leaks, Memory Usage, Garbage Collection,
Errors, Events, Frames, Functions, Unknown.** Plus severity, source type (Game UI / FrameXML, shared
libraries, addons, EqDebug itself), combat or out of combat, recording period, a single addon and the
incident selected on the graph. They combine. The search box accepts words and `addon:name`,
`sev:red`, `cat:leaks`. Default order: severity, then measured impact.

## Troubleshooting workflow

1. Play normally with EqDebug recording (Monitor is on by default and cheap).
2. When the problem happens, open `/eqd`, press the wrench (**Troubleshoot**) and choose the symptom:
   spikes, low FPS, memory, lag, errors.
3. Read the top findings. Each says **what**, **how sure** (Measured / Likely / Inconclusive), the
   **evidence** and **what to try**.
4. If it cannot name a culprit (Monitor mode), switch to Profile and record the problem again.
5. To test a suspected addon, record once with it and once without it, then **History > Compare**
   (shift-click two sessions). EqDebug never disables addons itself.
6. Export the ZIP if you want someone else to look.

*Confidence:* **Measured** is a direct reading. **Likely** is supported by measurements but not proven.
**Inconclusive** is a pattern with too little evidence. Correlation is never written as cause.

## Export a diagnostic ZIP

The game cannot write files, so:

1. `/eqd export` (or the export icon). EqDebug builds the report and puts it in SavedVariables.
2. `/reload` or log out: that is when the game writes it to disk. *Unsaved data is lost if the game
   crashes first.*
3. Run **EqDebug Exporter** (`EqDebug-Exporter.zip`): window, or `python -m eqdebug_exporter export`.
   It finds your install, lists the prepared report and every saved session, and writes
   `EqDebug_Report_YYYY-MM-DD_HH-MM-SS.zip`.

The ZIP holds: `manifest.json summary.txt session.json addons.csv frames.csv events.csv functions.csv
fps.csv latency.csv memory.csv garbage_collection.csv spikes.json errors.log diagnostics.json system.json`.
It never contains passwords, tokens, chat, addon message contents, account, realm or character names;
paths and error text are sanitised in the addon **and again** in the exporter. Schema: [Docs/REPORT_SCHEMA.md](Docs/REPORT_SCHEMA.md).

### Reading a report

`python -m eqdebug_exporter validate REPORT.zip`, `summary REPORT.zip`, `extract REPORT.zip`,
`compare A.zip B.zip`. SavedVariables are parsed as **data** and never executed. ZIPs are checked
before opening: path traversal, links, duplicate names, oversize files and decompression bombs are
refused. Why no file API is used: [Docs/EXPORT_API_INVESTIGATION.md](Docs/EXPORT_API_INVESTIGATION.md).

## Commands

`/eqdebug`, `/eqd` open or close the window. `/eqd record | pause | resume | stop | reset`,
`mode monitor|profile|deep`, `widget`, `export`, `troubleshoot`, `profile on|off`, `gc` (one manual
collection, marked on the timeline), `status`, `inspect FrameName`, `global Name`, `help`.

## Performance overhead

EqDebug measures its own CPU (high resolution timer) and reports it as a finding, separate from
everything else. **The target is under 1% median FPS impact in Monitor mode; that is a target, not a
claim.** What has been measured so far, and what has not, is in [Docs/BENCHMARKS.md](Docs/BENCHMARKS.md):

- Measured (synthetic, LuaJIT, mocked client): the per-frame handler allocates nothing; the Monitor
  handler costs about 0.1 microsecond per frame there. This is a logic cost, **not an FPS measurement**.
- Not yet measured: in-game FPS impact of each mode, interface open versus closed. A repeatable
  protocol is documented.

## Known limitations

- Not run in a real client yet; see below.
- Lua CPU only. Not total system CPU, not render time, not network time. A frame-budget share is an
  estimate, and removing an addon is not guaranteed to give that many frames.
- Attribution exists only while Profile or Deep Scan was recording; nothing is inferred for earlier time.
  Without `C_AddOnProfiler`, a spike is attributed to the busiest addons of the **second** it happened in.
- A garbage collection pause cannot be separated from the frame that contains it; it is reported as
  contained or correlated.
- Latency is refreshed by the client only now and then. EqDebug cannot see packet loss, routing, Wi-Fi,
  your ISP or the server, and does not claim to.
- `scriptProfile` is read once at UI load, so enabling it needs a reload.
- Script hooks stay installed until reload (inactive when Deep Scan is off).
- Recordings live in memory and reach disk at `/reload` or logout.
- Per-addon memory needs a full object walk (throttled to every 5 s by default).

## Features that need in-game validation

Everything touching the real client: the window layout and fonts at 1.12's UI scale, the TGA icons loading,
tooltips, `GetNetStats` return order and refresh rate, `debugprofilestop` behaviour, real
`gcinfo()` threshold semantics, ClassicAPI function behaviour (`C_AddOnProfiler`, hooks,
`EnumerateFrames`), the error handler chain with other error addons, SavedVariables size and write time,
and the measured overhead of each mode.

## Development

```text
EqDebug.toc     the addon lives at the repository root: this file, plus Compatibility/, Core/,
                Diagnostics/, Export/, Profiler/, Storage/, UI/, Assets/ and LICENSE.pfDebug
Exporter/       the standalone exporter (Python 3.9+, no dependencies) and its tests
Tests/          mocked-client Lua suite and synthetic fixtures
Scripts/        lint, packaging, benchmark, icon generator
Docs/           architecture, report schema, measurements, testing, benchmarks, upstream audit
```

```text
python Scripts/lint_lua50.py          # the real 1.12 compatibility gate
luajit Tests/run.lua                  # Lua suite
cd Exporter && python -m pytest tests # exporter, packaging and cross-language tests
python Scripts/package.py --check     # reproducible EqDebug.zip and EqDebug-Exporter.zip
luajit Scripts/bench.lua              # synthetic logic benchmark
```

[Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) explains the diagnostic engine;
[Docs/MEASUREMENTS.md](Docs/MEASUREMENTS.md) says which numbers are observed, estimated or unavailable.

## Upstream attribution

| Upstream | Commit | Licence |
|----------|--------|---------|
| [shagu/pfDebug](https://github.com/shagu/pfDebug) | `6f305a9b141cead0d2d141e81dc4e860db3acbbc` | MIT, (c) 2018 Shagu |
| [brues-code/pfDebug](https://github.com/brues-code/pfDebug) | `22b3a74f0caa099d572f5cb712f51dff70175d97` | MIT, (c) 2018 Shagu |

brues-code's rewrite is the profiling foundation. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
records which methods came from where, and the notice is shipped as `EqDebug/LICENSE.pfDebug`.
The visual design follows [EqUpdater](https://github.com/Equadis/EqUpdater) (design reference only; no
code copied). EqDebug is MIT licensed; see [LICENSE](LICENSE).

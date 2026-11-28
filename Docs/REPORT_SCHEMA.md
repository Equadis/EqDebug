# Report schema (version 1)

`schema` is `1` in `manifest.json`, `session.json`, `diagnostics.json` and `system.json`. The exporter
refuses an archive with another schema. Units: time in **seconds since the recording started** unless a
field name says otherwise; frame times and latency in **milliseconds**; memory in **kilobytes**; Lua CPU in
**milliseconds of Lua time per second**. A missing value (`null` in JSON, empty in CSV) means *not
measured*, never zero.

## Where the data comes from

Two sources produce the same report shape:

1. **Prepared report**: `/eqd export` builds `EqDebugDB.report` with `Export/Report.lua`.
2. **Saved session**: `EqDebugDB.sessions[n]` is converted by `Exporter/eqdebug_exporter/report.py:from_pack`
   using the analysed rows stored with the session (`pack.diag`).

Both pass through `report.scrub` (sensitive keys dropped, strings sanitised) before files are written.

## Files

| File | Content |
|------|---------|
| `manifest.json` | schema, tool and exporter versions, file list, units, recording duration, privacy statement, generation time |
| `summary.txt` | the summary: largest spike contributors, sustained FPS loss, suspected leaks, allocation, network, errors, recommended actions, coverage and limitations |
| `session.json` | session id, name, mode, duration, fps statistics (average, median, 1% low), frame statistics, incident counts by severity, thresholds, coverage seconds per mode, marks |
| `addons.csv` | one row per addon: CPU average / median / p95 / p99 / peak / total (ms per s), memory (first, now, max), allocation rate and peak, retained readings, spike involvement, messages and bytes |
| `frames.csv` | Deep Scan: frame, owner, CPU total and per second, calls, calls per second, allocation |
| `events.csv` | Deep Scan: event, fires, handler calls, CPU, fires per second, listeners, allocation |
| `functions.csv` | Deep Scan: function, owner, exclusive and inclusive CPU, calls |
| `fps.csv` | one row per second (folded rows for old data): fps average and minimum, longest frame, latency, memory and its maximum, Lua CPU, allocation, collections, errors, combat, incidents |
| `latency.csv` | latency readings, one per **changed** value |
| `memory.csv` | memory right after each collection |
| `garbage_collection.csv` | each collection: freed, before and after, allocated since the last, interval, containing frame time, manual, near a spike |
| `spikes.json` | every stored incident (severity, peak, duration, fps before and after, combat, latency and age, memory, collection flags, attribution kind, contributors, recent events, preceding frame times) |
| `errors.log` | each distinct error: count, first and last time, addon, sanitised message and stack, related incidents |
| `diagnostics.json` | the model rows: id, category, source, issue, severity, confidence, score, impact, trend, evidence[], action, incidents[], plus counts, notes, limitations and coverage |
| `system.json` | client version and build, EqDebug version, **capability flags**, loaded addon names and versions, units |

## Row fields (`diagnostics.json`)

`severity` 0 = info (green), 1 = warning (amber), 2 = critical (red). `confidence` is `measured`,
`likely` or `inconclusive`. `category` is one of `spikes fpsloss network leaks memory gc errors events
frames functions unknown`. Row ids are stable: `cpu:<addon>`, `spike:<n>`, `spiker:<addon>`,
`leak:<addon>`, `churn:<addon>`, `mem:<addon>`, `gc:total`, `error:<n>`, `net.*`, `event:<name>`,
`frame:<name>|<owner>`, `func:<name>`, `unattributed:*`, `overhead:self`, `pair:<a>+<b>`.

## Privacy

Never included: passwords, credentials, tokens, private messages, chat, addon message **contents**
(only counts and byte sizes), account, realm, character or guild names. Paths keep only the addon
name (`AddOns\Name\file.lua`); home directories become `<home>`; player links become `[player]`;
`key=value` pairs for secret-like keys become `<redacted>`. Spreadsheet cells that begin with `= + - @`
are prefixed with `'` so they cannot run as formulas.

## SavedVariables format

`EqDebugDB = { schema = 1, settings = {...}, sessions = { pack, ... }, report = {...} }`. The exporter
reads it with `luadata.py`, which accepts only tables, strings, numbers, booleans and nil, and enforces
size, depth, node and string limits. It never evaluates Lua.

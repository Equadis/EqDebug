# Testing

## What the tests are, and are not

The Lua suite runs on **LuaJIT (Lua 5.1)** against a **mocked** 1.12 client
(`Tests/mock_wow.lua`): a scriptable clock, memory counter, addons, frames and events. Passing means the
logic is right for the behaviours the mock reproduces. It is **not in-game validation**. Where the mock
could differ from the real client is listed under [In-game checks](#in-game-checks).

Because LuaJIT accepts syntax that Lua 5.0 rejects, `Scripts/lint_lua50.py` is the compatibility gate:
it blanks comments and strings, then rejects `...`, `#`, `%`, `select`, `string.match`, `gmatch`, string
method calls, `math.huge`, `xpcall` with arguments, ClassicAPI-only helpers, `SetSize`, `SetShown` and
other calls the client lacks. A real Lua 5.0 interpreter was not available; no claim is made that the
code was executed under one.

### Lua 5.0 behaviours the tests cannot reproduce

LuaJIT behaves like 5.1 here, so these are enforced by convention and review, not by the suite:

- **Table length is stored apart from the keys.** Setting the tail of an array to `nil` leaves
  `table.getn` too large; EqDebug trims with `Util.truncate` (`table.remove`), and the lint rejects the
  `getn ... = nil` pattern. Arrays with their own counter (`Series`, `Ring`) never call `getn`.
- **A closure made in a `for` loop shares the loop variable.** Every closure created inside a loop
  captures a `local` copied from the loop variable (`local m = list[i]`), never `i` itself. This was
  checked by reading the code; the lint cannot see it.
- **At most 32 upvalues per function**, checked by the lint from the bytecode listing.
- No `%`, `#`, `...`, `select`, string methods (see the lint).

## Running

```text
python Scripts/lint_lua50.py --self-test && python Scripts/lint_lua50.py
luajit Tests/run.lua [filter]
cd Exporter && python -m pytest tests -q
```

## Coverage of the specification

| Area | Where |
|------|-------|
| Vanilla Lua compatibility | lint, `test_compat.lua` (runs the lint) |
| Missing / available ClassicAPI; scriptProfile; C_AddOnProfiler | `test_compat.lua`, `test_profiler.lua` |
| CPU profiling on and off; mode transitions; repeated start/stop; duplicate-hook prevention | `test_profiler.lua` |
| Spike detection, low-FPS sessions, grouping, storage bounds | `test_spikes.lua`, `test_scenarios.lua` |
| Sustained CPU, nested CPU | `test_cpu.lua` |
| Leak, cache, churn, collections | `test_memory.lua`, `test_scenarios.lua` |
| Network staleness, latency spikes, classification | `test_network.lua` |
| Error dedupe, recursion guard, cap, spam | `test_errors.lua` |
| Persistence, migration, retention, long sessions | `test_store.lua` |
| Report, privacy | `test_report.lua`, `Exporter/tests/test_report_cli.py` |
| ZIP create, extract, unsafe archives, malformed reports | `Exporter/tests/test_zip.py` |
| SavedVariables parsing (untrusted input) | `Exporter/tests/test_luadata.py` |
| UI filtering, sorting, graph aggregation | `test_ui.lua` |
| Session comparison | `test_compare.lua` |
| Packaging, reproducibility | `Exporter/tests/test_package.py` |
| Lua writes SavedVariables, Python reads them | `Tests/dump_sv.lua` + `Exporter/tests/` |

## Synthetic fixtures (`Tests/lua/test_scenarios.lua`)

1. an addon using CPU continuously; 2. an addon causing a large spike every 30 s; 3. retained memory
growth; 4. high allocation with stable retained memory; 5. high latency with stable frame times;
6. low fps without addon CPU; 7. repeated Lua errors; 8. several addons in the same incidents;
9. missing profiling capabilities; 10. a long session with thousands of incidents. Each asserts what
the troubleshooter says **and what it must not say** (for example: a leak is never "confirmed", the
network finding never names packet loss, monitor-mode spikes carry no invented attribution).

## In-game checks

Not covered by any mock, to be done in a real client (see also the README):

- the window at the client's UI scale, font metrics, tooltip behaviour, texture loading of the TGA icons
- `GetNetStats` return order and refresh rate; `debugprofilestop` semantics when other addons call
  `debugprofilestart`
- `gcinfo()` threshold semantics (the collection detector assumes a new threshold after each collection)
- ClassicAPI behaviour: `C_AddOnProfiler.GetAddOnMetric`, `HookScript` with intrinsic bindings,
  `EnumerateFrames`, `GetFrameCPUUsage`, `GetFunctionCPUUsage`, `_classicapi_GcTagOf`
- error-handler chaining with other error addons
- SavedVariables size and write time with ten saved sessions
- the measured overhead of each mode ([BENCHMARKS.md](BENCHMARKS.md))

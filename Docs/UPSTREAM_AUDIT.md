# Upstream audit

Both repositories were cloned and read in full before any EqDebug code was written.

| | shagu/pfDebug | brues-code/pfDebug |
|--|---------------|--------------------|
| Commit used | `6f305a9b141cead0d2d141e81dc4e860db3acbbc` | `22b3a74f0caa099d572f5cb712f51dff70175d97` |
| Licence | MIT, `Copyright (c) 2018 Shagu` | MIT, `Copyright (c) 2018 Shagu` (the fork kept the original notice and added none) |
| Size | 2 Lua files, 516 lines | 10 Lua files, XML, 1066 lines |
| Needs | nothing (stock 1.12) | ClassicAPI (`Dependencies: !!!ClassicAPI`), Lua 5.1 syntax |
| Date of the audit | 2026-11-28 | 2026-11-28 |

## What each one does

**shagu/pfDebug** (`pfDebug.lua`, `analyzer.lua`)
- A widget: `gcinfo()` sampled every 0.1 s into a draining "peak" bar and once a second into current and
  maximum memory, rate, and the time of the last cleanup.
- An analyzer that discovers frames by walking `GetChildren()` and then **replaces** each frame's
  `OnEvent` and `OnUpdate` with a wrapper that times the original with `GetTime()` and `gcinfo()`.
  It works on a stock client, but replacing handlers changes `GetScript` for everyone, breaks when
  another addon replaces them again, and measures only to millisecond resolution.

**brues-code/pfDebug** (`core.lua`, `track.lua`, `widget.lua`, `fstack.lua`, `window.lua`, `tabs/*`)
- Needs ClassicAPI. A once-a-second sampler: per-addon memory and CPU deltas (a counter that drops
  means a reset), `UpdateAddOnMemoryUsage` / `GetAddOnCPUUsage`, script and event CPU totals, and
  collection detection from a changed `gcinfo()` threshold. Rates in a window that contained a collection hold
  the previous value.
- `track.lua`: `EnumerateFrames` with `GetFrameCPUUsage` deltas; **non-replacing** hooks through the
  intrinsic PRECALL and POSTCALL script bindings that measure allocation around `OnUpdate` and `OnEvent`
  and CPU per event; an event capture frame; the hooks stay until reload.
- `tabs/globals.lua`: a walk of `_G` (and `string`, `table`, `math`, `C_*`) with `GetFunctionCPUUsage` per
  function, ownership via `_classicapi_GcTagOf`, and detection of replaced ClassicAPI functions.
- `fstack.lua`: adds owner, CPU and allocation to ClassicAPI's `/fstack` tooltip.
- `window.lua`, `tabs/*`, `pfDebug.xml`: a ScrollBox-based, sortable, searchable analyzer. Replaced.

## What EqDebug took, and how

Method and structure, rewritten (the upstream is 5.1 syntax and its own namespaces): see the table in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). In short:

| Kept | From | Where |
|------|------|-------|
| Once-a-second sampler, delta-with-reset rule, collection detection by threshold, "hold the rate across a collection window" | brues-code `core.lua` | `Profiler/Profiler.lua` |
| Frame scan, non-replacing script hooks with allocation per script, event capture, hooks stay until reload | brues-code `track.lua` | `Profiler/Deep.lua` |
| Global function walk, ownership tags | brues-code `tabs/globals.lua` | `Profiler/Deep.lua` |
| `/fstack` annotation | brues-code `fstack.lua` | `Compatibility/Compat.lua`, `Profiler/Deep.lua` |
| Compact widget and tooltip | both widgets | `UI/Widget.lua` |

**Unified backend:** both upstreams ran their own sampler; EqDebug has one. There is a single driver frame,
one frame handler, one second step, one set of hooks.

## What EqDebug did not take, and why

- **shagu's handler-replacing analyzer.** It replaces `OnUpdate` and `OnEvent` scripts, which changes what
  `GetScript` returns for other addons and cannot be undone without a reload. EqDebug's rule is to
  measure without replacing handlers. The cost: **frame-level attribution needs ClassicAPI**; on a stock
  client EqDebug offers Monitor mode only. A stock-client fallback that wraps handlers could be added as an
  explicit, opt-in "compatibility" mode; it is not part of 1.0 (see [CHANGELOG](../CHANGELOG.md)).
- **The peak bar** of the widget (largest allocation in 0.1 s). The timeline's allocation panel and
  the incident records cover this; the widget stays three numbers.
- **ScrollBox window, XML templates, pfUI skinning.** Replaced by the new interface, which uses plain frames.

## Behaviour notes found during the audit

- `track.lua` registers `RegisterAllEvents` on a capture frame; EqDebug guards it with a capability check.
- brues-code's `fstack.lua` and `Compat` hook rely on `ClassicAPI_DebugTools`; EqDebug installs the hook
  only if that addon is loaded.
- Both upstreams assume `GetTime()`-resolution timing in places; EqDebug uses `elapsed` for frames and
  `debugprofilestop()` only for its own overhead.

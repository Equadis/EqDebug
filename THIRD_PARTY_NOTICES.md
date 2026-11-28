# Third-party notices

## pfDebug (Shagu) and pfDebug (brues-code)  -  MIT

EqDebug is built on two upstream projects. Both are licensed under the MIT
licence, and both carry the same notice: `Copyright (c) 2018 Shagu`. The full
licence text is shipped as `EqDebug/LICENSE.pfDebug`. The notice must stay with
every copy or substantial portion of the code listed below.

| Upstream | Commit used | Licence |
|----------|-------------|---------|
| https://github.com/shagu/pfDebug | `6f305a9b141cead0d2d141e81dc4e860db3acbbc` | MIT, (c) 2018 Shagu |
| https://github.com/brues-code/pfDebug | `22b3a74f0caa099d572f5cb712f51dff70175d97` | MIT, (c) 2018 Shagu (unchanged by the fork) |

### What came from where

The upstream files were read in full and their methods were ported into the
EqDebug engine. Most of the code was rewritten for Lua 5.0 compatibility (the
upstream sources need ClassicAPI's Lua 5.1 syntax) and for the unified
profiler. The file headers in the files below say which method they carry.

| EqDebug file | Upstream origin | What was kept |
|--------------|-----------------|---------------|
| `Profiler/Profiler.lua` | brues-code `core.lua` | The once-a-second sampler; per-addon memory and CPU deltas where a drop in a cumulative counter means a reset; garbage collection detection from a changed `gcinfo()` threshold; the rule that a window with a collection holds the previous allocation rate. |
| `Profiler/Deep.lua` | brues-code `track.lua` | Frame scan with `EnumerateFrames`, per-frame CPU and call deltas, intrinsic PRECALL/POSTCALL hooks around OnUpdate and OnEvent that measure allocation per script, an event capture frame, the rule that hooks stay installed until reload. |
| `Profiler/Deep.lua` (global scan) | brues-code `tabs/globals.lua` | Walking `_G` and `string`, `table`, `math`, `C_*` for functions, `GetFunctionCPUUsage` per function, ownership through `_classicapi_GcTagOf`, detection of replaced ClassicAPI functions. |
| `UI/Widget.lua` | brues-code `widget.lua`, shagu `pfDebug.lua` | The idea and shape of the compact draggable widget with a tooltip. The draining allocation peak bar was **not** kept. |
| `Compatibility/Compat.lua`, `Profiler/Deep.lua` (`AnnotateTooltip`) | brues-code `fstack.lua` | Adds owner, CPU and allocation lines to the ClassicAPI frame stack tooltip, installed only when `ClassicAPI_DebugTools` is loaded. |
| `Profiler/Deep.lua` (`Inspect`, `Highlight`) | shagu `analyzer.lua` | The idea of looking at one frame by name. No code was copied. |

The upstream user interface (`window.lua`, `pfDebug.xml`, `tabs/*.lua`,
`analyzer.lua`) was replaced, not ported. shagu's handler-replacing analyzer
was deliberately **not** carried over (see `Docs/UPSTREAM_AUDIT.md`).

## ClassicAPI (brues-code)  -  GPL-3.0

EqDebug **calls** ClassicAPI's documented Lua API at run time when ClassicAPI is
installed. No ClassicAPI source is copied into this repository and no ClassicAPI
file is distributed with it. The repository is referenced for API documentation
only: https://github.com/brues-code/ClassicAPI (commit
`54c78d0a95ee8ad7bf958f0facf1e8ee0591b605` read for this work).

## EqUpdater (Equadis)  -  design reference only

The colour palette and interface principles follow EqUpdater. No code is
copied. EqUpdater itself is a derivative of Octo Updater (rebasedkon); see its
`NOTICE`.

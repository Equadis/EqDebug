# What is observed, estimated or unavailable

**Observed** = read directly from the client. **Estimated** = computed from observed values with a
stated assumption. **Unavailable** = this client cannot provide it; the interface shows "n/a" and the
report leaves the field empty. Nothing unavailable is shown as zero.

| Quantity | Class | Source and notes |
|----------|-------|------------------|
| Frame time | observed | the `elapsed` of `OnUpdate`, per frame |
| FPS | observed | frames divided by the time they took, per second |
| Baseline fps | estimated | rolling, spike-resistant average of frame time |
| FPS before / after an incident | observed | mean of the 30 frames either side |
| Latency | observed | `GetNetStats`; refreshed by the client only now and then, so stepwise |
| Bandwidth in / out | observed | `GetNetStats` |
| Lua memory (total) | observed | `gcinfo()` |
| Per-addon memory | observed, **ClassicAPI** | `UpdateAddOnMemoryUsage` + `GetAddOnMemoryUsage` (every 5 s) |
| Retained memory | observed | memory read right after a collection |
| Collections | observed | a changed `gcinfo()` threshold between two frames |
| Memory freed by a collection | observed | memory before and after the frame it ran in |
| GC pause | **unavailable** alone | only the whole frame containing it is observable; reported as contained / correlated |
| Allocation rate (total) | estimated | positive memory growth between frames, collections excluded |
| Allocation rate (per addon) | estimated, **ClassicAPI** | growth between readings in windows with no collection (a lower bound) |
| Per-addon CPU, exact | observed, **ClassicAPI + scriptProfile** | `GetAddOnCPUUsage` deltas |
| Per-addon CPU, from the profiler | estimated, **ClassicAPI** | `C_AddOnProfiler` average ms per tick times fps |
| Spike contributors, per tick | observed, **C_AddOnProfiler** | `LastTime` for the tick |
| Spike contributors, per second | estimated | the busiest addons of the whole second |
| CPU per call, calls | observed, **ClassicAPI + scriptProfile** | frames and functions only; not available per addon |
| Inclusive and exclusive CPU | observed, **ClassicAPI** | `GetFunctionCPUUsage(fn, true/false)` |
| Frame-budget share | estimated | Lua ms per frame divided by frame time |
| Share of Lua CPU | estimated | an addon's average divided by the sum of addons |
| Allocation per script | observed, **ClassicAPI hooks** | memory change around OnUpdate and OnEvent scripts |
| Event rates, listeners | observed, **ClassicAPI** | capture frame; `GetFramesRegisteredForEvent` |
| Addon message counts and size | observed | wrapper around `SendAddonMessage`; sender from the call stack when it can be read |
| Lua errors | observed | error handler chain |
| Total system CPU, GPU, render time | **unavailable** | not exposed to addons; never claimed |
| Packet loss, routing, ISP, Wi-Fi, server load | **unavailable** | not exposed; never claimed |
| Effect of removing an addon on fps | not predicted | only a controlled comparison shows it |
| EqDebug's own CPU | observed | `debugprofilestop()` around its handler; script-profiler value too where available |
| EqDebug's own memory | observed, **ClassicAPI** | per-addon memory of EqDebug |

## Wording rules the code follows

- A leak is **suspected**, never confirmed. A pairing of addons is **often busy together**, never a
  conflict. A latency spike near an incident is a **correlation**.
- "Measured Lua script time" is never called "CPU usage" without that qualifier.
- Estimated improvements are labelled estimates and carry the line "does not guarantee a matching fps
  gain".

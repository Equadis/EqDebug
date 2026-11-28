# Benchmarks

**Target:** under 1% median FPS impact in Monitor mode, in a documented, repeatable environment.
This is a target, not a claim: the in-game measurement has not been done.

## 1. Synthetic logic cost (done)

`luajit Scripts/bench.lua` runs EqDebug's per-frame handler for 36,000 frames (10 minutes at 60 fps), with the
second step amortised in, against the mocked client. It reports microseconds per frame and kilobytes
allocated per minute.

Result on the development machine (LuaJIT 2.1, Windows 10, mocked client):

| Mode | us per frame | KB per minute | Series rows |
|------|-------------:|--------------:|------------:|
| Idle (loaded, not recording) | 0.083 | 0 | 0 |
| Monitor | 0.111 | 21.5 | 600 |
| Profile (ClassicAPI, scriptProfile) | 0.083 | 42.8 | 600 |
| Profile (C_AddOnProfiler) | 0.167 | 28.3 | 600 |
| Deep Scan (ClassicAPI, scriptProfile) | 0.139 | 42.3 | 600 |

**How to read this.** These are logic costs on LuaJIT with a mocked client. The game runs Lua 5.0, an
interpreter several times slower, next to a renderer, and the mock returns instantly from calls that
cost real time in the game (`UpdateAddOnMemoryUsage`, `EnumerateFrames`). The numbers say that the
steady-state frame step does no per-frame allocation (also asserted in the test suite), that nothing in
it is expensive, and which mode costs more than which. **They say nothing about FPS.** The Deep Scan row does
not include a real frame scan or function walk, which the mock makes empty.

## 2. In-game protocol (not yet run)

Environment: fixed character and location, fixed camera, graphics settings written down,
vsync off, same addon set, no other programs, 10 minute runs, three repeats per condition in randomised
order. Record frame time with an external tool (for example a frame-capture utility) or with `GetFramerate`
sampled by a minimal reference addon, whichever is used for all conditions.

| Condition | What is loaded |
|-----------|----------------|
| A. Baseline | no EqDebug installed |
| B. Idle | EqDebug installed, not recording, window closed |
| C. Monitor, closed | recording, window closed |
| D. Monitor, open | recording, window open on the graph |
| E. Profile | Profile mode, window closed |
| F. Deep Scan | Deep Scan, window closed |

Report the median frame time and 1% low of each run, the median of the three, and the difference from A as
a percentage with the run-to-run spread. EqDebug's own measured cost is in the `EqDebug profiling
overhead` row of the diagnostic results and in `session.overhead`; compare it with the external numbers.

| Condition | Median FPS | vs baseline | Status |
|-----------|-----------:|------------:|--------|
| A-F | | | **not measured** |

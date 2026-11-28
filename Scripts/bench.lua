-- Synthetic logic-cost benchmark of EqDebug's own handlers.
--
--   luajit Scripts/bench.lua
--
-- IMPORTANT: this measures how long EqDebug's Lua takes to run its per-frame and
-- per-second steps on LuaJIT, against a mocked client. It is NOT a measurement of
-- in-game FPS impact: the game runs Lua 5.0 (an interpreter several times slower
-- than LuaJIT) beside a renderer. Use it to compare modes with each other and to
-- catch regressions. The in-game protocol is in Docs/BENCHMARKS.md.

local realGc = collectgarbage      -- the mock replaces the global
local H = dofile("Tests/harness.lua")
local Mock = H.Mock

local FRAMES = 36000          -- 10 minutes at 60 fps
local DT = 1 / 60

local function Boot(opts)
  opts.db = { schema = 1, settings = { autoStart = false }, sessions = {} }
  return H.boot(opts)
end

local function Measure(label, opts, mode, setup)
  local E = Boot(opts)
  if mode ~= "monitor" then E.Core.SetMode(mode) end
  E.Core.Record()
  if setup then setup(E) end
  local P = E.Profiler
  realGc("collect")
  realGc("stop")
  local k0 = realGc("count")
  local c0 = os.clock()
  for i = 1, FRAMES do
    Mock.now = Mock.now + DT
    P.OnUpdate(DT)
    if Mock.cpu then Mock.cpu.Alpha = (Mock.cpu.Alpha or 0) + 0.4 end
  end
  local cpu = os.clock() - c0
  local grown = realGc("count") - k0
  realGc("restart")
  local s = E.Core.session
  local o = s.overhead
  local frameUs = cpu / FRAMES * 1e6
  return {
    label = label, frameUs = frameUs, kbPerMin = grown / (FRAMES / 3600), rows = s.series:count(),
    secondStepUs = (o.ms / math.max(o.frames, 1)) * 1000,
  }
end

local results = {}
results[#results + 1] = Measure("Monitor", {}, "monitor")
results[#results + 1] = Measure("Profile (ClassicAPI, scriptProfile)", { classic = true, scriptProfile = true }, "profile")
results[#results + 1] = Measure("Profile (C_AddOnProfiler)", { classic = true, profiler = true }, "profile")
results[#results + 1] = Measure("Deep Scan (ClassicAPI, scriptProfile)", { classic = true, scriptProfile = true }, "deep")

-- idle: loaded, not recording
do
  local E = Boot({})
  local c0 = os.clock()
  for i = 1, FRAMES do Mock.frame(DT) end
  results[#results + 1] = { label = "Idle (loaded, not recording)", frameUs = (os.clock() - c0) / FRAMES * 1e6, kbPerMin = 0, rows = 0, secondStepUs = 0 }
end

print(string.format("%-40s %12s %14s %10s", "mode", "us / frame", "KB / minute", "rows"))
for _, r in ipairs(results) do
  print(string.format("%-40s %12.3f %14.2f %10d", r.label, r.frameUs, r.kbPerMin, r.rows))
end
print("")
print("Logic cost on LuaJIT with a mocked client. Not an FPS measurement.")
print(string.format("At 60 fps the frame budget is %.0f us; Monitor's handler is %.4f%% of it on this machine (LuaJIT).",
  1e6 / 60, results[1].frameUs / (1e6 / 60) * 100))

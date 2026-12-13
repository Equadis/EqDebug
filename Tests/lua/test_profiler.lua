local realGc = collectgarbage      -- the mock replaces the global
local H = dofile("Tests/harness.lua")
local Mock = H.Mock

local function boot(opts)
  opts = opts or {}
  opts.db = opts.db or { schema = 1, settings = { autoStart = false }, sessions = {} }
  return H.boot(opts)
end

local function Frames()
  local n = 0
  for _, f in ipairs(Mock.frames) do if f.name == "EqDebugDriver" then n = n + 1 end end
  return n
end

return function(t)
  t.case("an internal fault is contained: no error popups, recording stops after three", function()
    local E = boot()
    E.Core.Record()
    Mock.run(3, 60)
    t.eq(E.Profiler.faults, 0, "faults during a clean run: " .. tostring(E.Profiler.lastFault))
    local s = E.Core.session
    s.spikes = nil                       -- break something the frame step needs
    local before = #Mock.chat
    Mock.run(1, 60)
    t.ok(E.Profiler.faults >= 3)
    t.eq(E.Profiler.state, "idle")
    t.ok(#Mock.chat > before, "no message about the stop")
    t.eq(Mock.lastError, nil, "the fault reached the error handler")
  end)

  t.case("recording fills the series once per second", function()
    local E = boot()
    E.Core.Record()
    t.eq(E.Profiler.state, "recording")
    Mock.run(10.5, 60)
    local n = E.Core.session.series:count()
    t.ok(n >= 9 and n <= 11, "rows: " .. n)
    local row = E.Core.session.series:row(5, {})
    t.near(row.fps, 60, 2)
    t.near(row.ftmax, 16.7, 1)
    t.eq(row.cpu, -1, "monitor mode must not invent a CPU value")
  end)

  t.case("repeated start and stop never duplicates hooks or the driver", function()
    local E = boot()
    for i = 1, 25 do
      E.Core.Record()
      Mock.run(1.2, 30)
      E.Core.Stop()
    end
    t.eq(Frames(), 1)
    t.ok(E.Errors.IsInstalled())
    -- the error handler chain: one wrapper over the original
    local h = Mock.errHandler
    Mock.lastError = nil
    h("x")
    t.eq(Mock.lastError, "x")
    t.eq(E.Profiler.state, "idle")
  end)

  t.case("stop halts collection and reporting", function()
    local E = boot()
    E.Core.Record()
    Mock.run(5.2, 60)
    local s = E.Core.session
    E.Core.Stop()
    local n = s.series:count()
    local frames = s.totals.frames
    Mock.run(5, 60)
    t.eq(s.series:count(), n)
    t.eq(s.totals.frames, frames)
  end)

  t.case("pause excludes paused time and resume continues the same session", function()
    local E = boot()
    E.Core.Record()
    Mock.run(5.1, 60)
    E.Core.Pause()
    local at = E.Profiler.SessionTime()
    Mock.now = Mock.now + 100
    Mock.run(3, 60)
    t.near(E.Profiler.SessionTime(), at, 0.01)
    E.Core.Resume()
    Mock.run(3.1, 60)
    t.near(E.Profiler.SessionTime(), at + 3.1, 0.2)
    t.eq(#E.Core.session.spikes.list, 0, "the pause must not look like a freeze")
  end)

  t.case("a slow frame is captured with context", function()
    local E = boot()
    E.Core.Record()
    Mock.run(4, 60)
    Mock.fire("PLAYER_REGEN_DISABLED")
    Mock.frame(0.150)
    Mock.run(2, 60)
    local s = E.Core.session
    t.eq(#s.spikes.list, 1)
    local inc = s.spikes.list[1]
    t.eq(inc.sev, 3)
    t.ok(inc.combat, "combat state was not recorded")
    t.eq(inc.mode, "monitor")
    t.eq(inc.attribution, "none", "no profiling: no attribution may be invented")
    t.eq(inc.culprits, nil)
  end)

  t.case("garbage collections are detected and manual ones are flagged", function()
    local E = boot()
    E.Core.Record()
    local s = E.Core.session
    Mock.run(2, 60, function(i) Mock.mem = Mock.mem + 40 end)
    -- an automatic collection: memory drops and the threshold changes
    Mock.mem = Mock.mem - 3000; Mock.thr = Mock.thr + 100
    Mock.run(1, 60)
    t.eq(#s.gcs, 1)
    t.ok(s.gcs[1].freed >= 2900 and s.gcs[1].freed <= 3100)
    t.no(s.gcs[1].manual)
    local ok = E.Core.CollectNow()
    t.eq(#s.gcs, 2)
    t.ok(s.gcs[2].manual)
    t.eq(s.meta.manualGC, 1)
    local marked = false
    for _, m in ipairs(s.marks) do if m.kind == "gc-manual" then marked = true end end
    t.ok(marked, "manual collection is not on the timeline")
    -- collection is never repeated automatically
    Mock.run(30, 30)
    t.eq(s.meta.manualGC, 1)
  end)

  t.case("latency is stored only when the client value changes", function()
    local E = boot()
    E.Core.Record()
    local s = E.Core.session
    Mock.net = { 1, 1, 55 }
    Mock.run(20.5, 30)
    t.eq(s.net.n, 1)
    Mock.net = { 1, 1, 70 }
    Mock.run(3, 30)
    t.eq(s.net.n, 2)
    t.ok(s.net:age(E.Profiler.SessionTime()) < 4)
  end)

  t.case("profile mode with scriptProfile records per-addon CPU", function()
    local E = boot({ classic = true, scriptProfile = true })
    t.ok(E.Core.SetMode("profile"))
    E.Core.Record()
    local s = E.Core.session
    for sec = 1, 12 do
      Mock.cpu.Alpha = (Mock.cpu.Alpha or 0) + 20      -- 20 ms of CPU every second
      Mock.run(1, 60)
    end
    local a = s.addons.Alpha
    t.ok(a and a.ring.n >= 10)
    t.near(a.ring:last(), 20, 1.5)
    t.eq(a.cpuSource, "script")
    t.near(s.addons.Beta.ring:last(), 0, 0.01)
    t.ok(s.coverage.cpu)
    local row = s.series:row(s.series:count(), {})
    t.ok(row.cpu >= 15)
  end)

  t.case("monitor mode records per-addon memory and no CPU", function()
    local E = boot({ classic = true, scriptProfile = true })
    E.Core.Record()
    local s = E.Core.session
    Mock.run(40, 60)
    t.eq(s.meta.mode, "monitor")
    t.ok(s.coverage.perAddonMemory)
    t.no(s.coverage.cpu)
    t.ok(s.addons.Alpha and s.addons.Alpha.mem and s.addons.Alpha.mem > 0)
    t.eq(s.addons.Alpha.ring.n, 0)
  end)

  t.case("profile mode without any CPU source reports no CPU at all", function()
    local E = boot({ classic = true, scriptProfile = false })
    E.Core.SetMode("profile")
    E.Core.Record()
    Mock.run(6, 60)
    local s = E.Core.session
    t.no(s.coverage.cpu)
    t.eq(s.addons.Alpha.ring.n, 0)
    local row = s.series:row(s.series:count(), {})
    t.eq(row.cpu, -1)
  end)

  t.case("C_AddOnProfiler attributes a spike to the addon measured in that tick", function()
    local E = boot({ classic = true, profiler = true })
    E.Core.SetMode("profile")
    E.Core.Record()
    Mock.run(4, 60)
    Mock.tick = { Alpha = 80, Beta = 3 }
    Mock.frame(0.2)
    Mock.run(2, 60)
    local inc = E.Core.session.spikes.list[1]
    t.eq(inc.attribution, "tick")
    t.eq(inc.culprits[1].addon, "Alpha")
    t.eq(inc.culprits[2].addon, "Beta")
  end)

  t.case("without per-tick data a spike gets the busiest addons of its second, labelled as such", function()
    local E = boot({ classic = true, scriptProfile = true })
    E.Core.SetMode("profile")
    E.Core.Record()
    Mock.run(5, 60)
    Mock.cpu.Beta = (Mock.cpu.Beta or 0) + 60
    Mock.frame(0.2)
    Mock.run(2.5, 60)
    local inc = E.Core.session.spikes.list[1]
    t.eq(inc.attribution, "second")
    t.eq(inc.culprits[1].addon, "Beta")
  end)

  t.case("mode transitions while recording", function()
    local E = boot({ classic = true, scriptProfile = true })
    E.Core.Record()
    Mock.run(3, 60)
    for _, m in ipairs({ "profile", "deep", "monitor", "deep", "profile" }) do
      t.ok(E.Core.SetMode(m))
      Mock.run(1.1, 60)
      t.eq(E.Profiler.mode, m)
      t.eq(E.Deep.Active(), m == "deep")
    end
    local s = E.Core.session
    t.ok(s.coverage.seconds.monitor > 0 and s.coverage.seconds.profile > 0 and s.coverage.seconds.deep > 0)
    t.eq(Frames(), 1)
  end)

  t.case("profiling off returns to monitor and clears Deep Scan", function()
    local E = boot({ classic = true, scriptProfile = true })
    E.Core.SetMode("deep")
    E.Core.Record()
    Mock.run(3, 60)
    E.Core.ProfilingOff()
    t.eq(E.Profiler.mode, "monitor")
    t.no(E.Deep.Active())
  end)

  t.case("EqDebug measures its own frame cost", function()
    local E = boot()
    E.Core.Record()
    Mock.run(5, 60)
    local o = E.Core.session.overhead
    t.ok(o.frames > 200)
    t.ok(o.ms > 0)
  end)

  t.case("reset clears statistics but keeps recording", function()
    local E = boot()
    E.Core.Record()
    Mock.run(5, 60)
    Mock.frame(0.3)
    Mock.run(2, 60)
    t.ok(#E.Core.session.spikes.list >= 1)
    E.Core.Reset()
    t.eq(#E.Core.session.spikes.list, 0)
    t.eq(E.Core.session.series:count(), 0)
    t.eq(E.Profiler.state, "recording")
    Mock.run(3, 60)
    t.ok(E.Core.session.series:count() >= 2)
  end)

  t.case("deep scan hooks each frame script once, however often it scans", function()
    local E = boot({ classic = true, scriptProfile = true })
    local hooks = {}
    local function MakeFrame(name)
      local f = { name = name }
      f.GetScript = function(self, s) return (s == "OnUpdate" or s == "OnEvent") and function() end or nil end
      f.HookScript = function(self, s, fn, binding) hooks[#hooks + 1] = name .. ":" .. s .. ":" .. tostring(binding) end
      f.GetDebugName = function() return name end
      f.GetObjectType = function() return "Frame" end
      return f
    end
    local list = { MakeFrame("F1"), MakeFrame("F2"), MakeFrame("F3") }
    EnumerateFrames = function(prev)
      if not prev then return list[1] end
      for i, f in ipairs(list) do if f == prev then return list[i + 1] end end
    end
    GetFrameCPUUsage = function() return 5, 10 end
    E.Core.SetMode("deep")
    E.Core.Record()
    local s = E.Core.session
    for i = 1, 6 do
      E.Deep.ScanFrames(s, 5)
    end
    t.eq(#hooks, 12, "expected 3 frames x 2 scripts x 2 bindings, hooks: " .. #hooks)
    t.eq(E.Deep.hookCount, 6)
    -- hooks do nothing once Deep Scan is off
    E.Core.SetMode("monitor")
    t.no(E.Deep.Active())
  end)

  t.case("wall-clock and session names", function()
    local E = boot()
    E.Core.Record()
    local name = E.Core.session.meta.name
    t.ok(name:find("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$"), name)
  end)

  t.case("monitor mode allocates little: bounded growth per minute", function()
    local E = boot()
    E.Core.Record()
    Mock.run(5, 60)
    realGc("collect"); realGc("stop")
    local before = realGc("count")
    for i = 1, 3600 do Mock.now = Mock.now + 1 / 60; E.Profiler.OnUpdate(1 / 60) end
    local grown = realGc("count") - before
    realGc("restart")
    -- the series stores one row of numbers per second; nothing is created per frame
    t.ok(grown < 100, "grew " .. grown .. " KB in a simulated minute")
  end)

  t.case("the per-frame handler creates no tables when nothing happens", function()
    local E = boot()
    E.Core.Record()
    Mock.run(3, 60)
    -- start just after a second boundary so the next 50 frames cannot cross another
    local rows = E.Core.session.series:count()
    while E.Core.session.series:count() == rows do Mock.now = Mock.now + 1 / 60; E.Profiler.OnUpdate(1 / 60) end
    if jit then jit.off() end          -- trace compilation itself allocates; measure the interpreter
    realGc("collect"); realGc("stop")
    local before = realGc("count")
    for i = 1, 50 do Mock.now = Mock.now + 1 / 60; E.Profiler.OnUpdate(1 / 60) end
    local grown = realGc("count") - before
    realGc("restart")
    if jit then jit.on() end
    t.ok(grown < 0.5, "frame step allocated " .. grown .. " KB")
  end)
end

-- EqDebug: the unified profiling backend.
--
-- One driver frame, one frame handler, one once-a-second sampler. The three
-- modes only decide which parts of the second step run:
--
--   monitor  frame times, latency, total Lua memory, GC, errors, incidents
--   profile  + per-addon CPU and memory, addon message counts
--   deep     + frame scan, event capture, global function CPU, script hooks
--
-- Method ported from brues-code/pfDebug core.lua (MIT, (c) 2018 Shagu): the
-- once-a-second sampler, per-addon deltas where a counter that drops means a
-- reset, collection detection from a changed gcinfo() threshold, and holding
-- the previous allocation rate across a window that contained a collection.
-- See THIRD_PARTY_NOTICES.md.

local E = EqDebug
local U = E.Util
local Compat = E.Compat
local Session = E.Session
local P = {}
E.Profiler = P

P.state = "idle"            -- idle | recording | paused
P.mode = "monitor"
P.session = nil
P.driver = nil

-- per-frame scratch, never reallocated
local secFrames, secMs, secMaxMs, secAlloc, secGc, secErr = 0, 0, 0, 0, 0, 0
local allocSinceGc = 0
local lastMem, lastThr = nil, nil
local lastGcT = 0
local secElapsed = 0
local clockStart = 0          -- GetTime() at the start of the recording
local pausedAt = nil
local recordedBefore = 0      -- seconds accumulated before the last resume
local lastMemT = -100         -- session time of the last per-addon memory reading
local memDueAfterGc = nil
local ovhA = nil              -- overhead timer
local secSamples = 0
local addonIndex = {}         -- loaded addon indexes, rebuilt when addons load
local addonListStamp = -1
local lastTop = {}            -- top CPU addons of the last second (name, ms)
local lastTopN = 0
local pendingAttribution = {} -- incidents waiting for the second's CPU deltas
local combat = false
local frameClockNow = 0

local getn, tinsert = table.getn, table.insert

-- [[ clocks ]]

local function SessionTime()
  if P.state == "paused" then return (pausedAt or clockStart) - clockStart + recordedBefore end
  return GetTime() - clockStart + recordedBefore
end
P.SessionTime = SessionTime

function P.Recording() return P.state == "recording" end

-- [[ capabilities for the current mode ]]

-- What a mode needs and whether this client can deliver it. Returns
-- { ok, needsReload, notes = { ... } }. `ok` is false only when the mode cannot
-- work at all; a mode that works with less data returns ok and a note.
function P.ModeStatus(mode)
  local c = Compat.caps
  local r = { ok = true, needsReload = false, notes = {}, cpu = false }
  if mode == "monitor" then
    if not c.gcinfo then table.insert(r.notes, "gcinfo() is missing: memory and collections are unavailable") end
    return r
  end
  if not c.classicapi and not c.addonMemory then
    r.ok = false
    table.insert(r.notes, "Needs ClassicAPI for per-addon data. Monitor mode is still available.")
    return r
  end
  if not c.addonMemory then table.insert(r.notes, "Per-addon memory is unavailable") end
  if c.cpuTimes then
    r.cpu = true
  elseif c.addonProfiler then
    r.cpu = true
    table.insert(r.notes, "CPU comes from C_AddOnProfiler (per-second estimate); scriptProfile=1 gives exact times")
  elseif c.addonCpuApi then
    r.needsReload = true
    table.insert(r.notes, "scriptProfile is off: enable it and reload for CPU times")
  else
    table.insert(r.notes, "CPU times are unavailable")
  end
  if mode == "deep" then
    if not c.enumFrames then table.insert(r.notes, "Frame scan is unavailable") end
    if not c.hookScript then table.insert(r.notes, "Allocation per script is unavailable") end
    if not c.functionCpu or not c.scriptProfile then table.insert(r.notes, "Function CPU needs scriptProfile=1") end
  end
  return r
end

-- [[ hooks that must exist at most once ]]

P.hooks = { driver = false, combat = false, messages = false, errors = false }

local function EnsureDriver()
  if P.driver then return end
  local f = CreateFrame("Frame", "EqDebugDriver", UIParent)
  P.driver = f
  f:Hide()
  f:RegisterEvent("PLAYER_REGEN_DISABLED")
  f:RegisterEvent("PLAYER_REGEN_ENABLED")
  f:RegisterEvent("ADDON_LOADED")
  f:SetScript("OnEvent", function() P.OnEvent(event) end)
  f:SetScript("OnUpdate", function() P.OnUpdate(arg1) end)
  P.hooks.driver = true
end

function P.OnEvent(ev)
  if ev == "ADDON_LOADED" then
    addonListStamp = -1          -- a load-on-demand addon changes the loaded list
  elseif ev == "PLAYER_REGEN_DISABLED" then
    combat = true
    local s = P.session
    if s and P.state == "recording" then
      s.combatSpans[getn(s.combatSpans) + 1] = { t0 = SessionTime(), t1 = nil }
    end
  elseif ev == "PLAYER_REGEN_ENABLED" then
    combat = false
    local s = P.session
    if s and getn(s.combatSpans) > 0 then
      local last = s.combatSpans[getn(s.combatSpans)]
      if not last.t1 then last.t1 = SessionTime() end
    end
  end
end

function P.InCombat() return combat end

-- [[ the per-frame step ]]

local function FillEvidence(s, inc, now, dtMs, gcThisFrame)
  inc.combat = combat
  inc.lat = s.net.lastValue
  inc.latAge = s.net:age(now)
  inc.memKB = lastMem
  inc.gcContained = gcThisFrame and true or false
  inc.gcNear = false
  local lastGc = s.gcs[getn(s.gcs)]
  if lastGc and now - lastGc.t <= 1 then
    inc.gcNear = true
    lastGc.spike = true
  end
  inc.mode = P.mode
  -- measured per-tick attribution, when the client has it
  if Compat.caps.addonProfiler and P.mode ~= "monitor" then
    inc.culprits = P.TickCulprits()
    if inc.culprits then inc.attribution = "tick" end
  end
  if not inc.culprits then
    if P.mode ~= "monitor" and (Compat.caps.cpuTimes or Compat.caps.addonProfiler) then
      inc.attribution = "pending"
      pendingAttribution[getn(pendingAttribution) + 1] = inc
    else
      inc.attribution = "none"
    end
  end
  if E.Deep and P.mode == "deep" then inc.events = E.Deep.RecentEvents() end
end

local function Step(elapsed)
  local s = P.session
  if not s or P.state ~= "recording" then return end
  local t0 = nil
  if Compat.caps.timer then t0 = debugprofilestop() end

  local dt = elapsed * 1000
  if dt <= 0 then return end
  frameClockNow = frameClockNow + elapsed
  secFrames = secFrames + 1
  secMs = secMs + dt
  if dt > secMaxMs then secMaxMs = dt end
  local totals = s.totals
  totals.frames = totals.frames + 1
  totals.frameMs = totals.frameMs + dt
  if dt > totals.frameMsMax then totals.frameMsMax = dt end

  -- collections: a changed threshold means one ran (Lua 5.0 sets a new
  -- threshold after every collection)
  local gcThis = false
  if Compat.caps.gcinfo then
    local mem, thr = gcinfo()
    if lastMem then
      if thr ~= lastThr then
        gcThis = true
        P.OnCollection(s, lastMem, mem, dt, false)
      elseif mem > lastMem then
        local d = mem - lastMem
        secAlloc = secAlloc + d
        allocSinceGc = allocSinceGc + d
      end
    end
    lastMem, lastThr = mem, thr
  end

  local now = SessionTime()
  local ev = s.spikes:frame(dt, now)
  if ev == "start" then
    FillEvidence(s, s.spikes.current, now, dt, gcThis)
    s.series.pendingInc = (s.series.pendingInc or 0) + 1
  elseif ev == "close" then
    local inc = s.spikes.closed
    if inc then
      Session.addMark(s, inc.t, "incident", string.format("%s %.0f ms", E.Spikes.SEVERITY[inc.sev] or "?", inc.peak))
    end
  end

  secElapsed = secElapsed + elapsed
  if secElapsed >= 1 then
    P.Second(s, secElapsed)
    secElapsed = 0
  end

  if t0 then
    local d = debugprofilestop() - t0
    if d >= 0 then
      s.overhead.ms = s.overhead.ms + d
      s.overhead.frames = s.overhead.frames + 1
      s.overhead.secondMs = s.overhead.secondMs + d
    end
  end
end

-- A bug in EqDebug must not turn into an error popup every frame. The step runs
-- under pcall; after three faults recording stops with one message.
P.faults = 0
P.lastFault = nil

function P.Fault(err)
  P.faults = P.faults + 1
  P.lastFault = tostring(err)
  if P.faults == 3 then
    if E.Core and E.Core.Print then
      E.Core.Print("Recording stopped after repeated internal errors. Last: " .. string.sub(P.lastFault, 1, 200))
    end
    P.state = "idle"
    if P.driver then P.driver:Hide() end
  end
end

function P.OnUpdate(elapsed)
  local ok, err = pcall(Step, elapsed)
  if not ok then P.Fault(err) end
end

-- a collection was seen between two frames (or the user forced one)
function P.OnCollection(s, preKB, postKB, frameMs, manual)
  local now = SessionTime()
  local g = {
    t = now, preKB = preKB, postKB = postKB, freed = preKB - postKB,
    allocSince = allocSinceGc, interval = now - lastGcT,
    ms = frameMs, baselineMs = s.spikes.baseline, manual = manual,
  }
  Session.addGc(s, g)
  secGc = secGc + 1
  if manual then
    s.meta.manualGC = s.meta.manualGC + 1
    Session.addMark(s, now, "gc-manual", "manual collection")
  end
  -- retained memory of the whole Lua state right after the collection
  Session.pushRetained(s.total, now, postKB, 240)
  lastGcT = now
  allocSinceGc = 0
  -- ask for a per-addon reading shortly after, to get retained memory per addon
  if P.mode ~= "monitor" and not manual then memDueAfterGc = now + 1 end
end

-- one-shot collection for diagnosis, never repeated automatically
function P.CollectNow()
  local s = P.session
  if not s or not Compat.caps.gcinfo then return false end
  local pre = gcinfo()
  collectgarbage()
  local post, thr = gcinfo()
  lastMem, lastThr = post, thr
  P.OnCollection(s, pre, post, nil, true)
  return true, pre - post
end

-- [[ per-tick attribution (C_AddOnProfiler) ]]

local function RefreshAddonIndex()
  local n = GetNumAddOns and GetNumAddOns() or 0
  if n == addonListStamp then return end
  addonListStamp = n
  addonIndex = {}
  for i = 1, n do
    if IsAddOnLoaded(i) then
      local name, title = GetAddOnInfo(i)
      addonIndex[getn(addonIndex) + 1] = { i = i, name = name, title = title }
    end
  end
end

function P.TickCulprits()
  local c = Compat.caps
  if not c.addonProfiler then return nil end
  RefreshAddonIndex()
  local metric = Enum and Enum.AddOnProfilerMetric and Enum.AddOnProfilerMetric.LastTime or 3
  local out = {}
  for k = 1, getn(addonIndex) do
    local a = addonIndex[k]
    if a.name ~= "EqDebug" then
      local ok, ms = pcall(C_AddOnProfiler.GetAddOnMetric, a.name, metric)
      if ok and ms and ms >= 0.5 then out[getn(out) + 1] = { addon = a.name, ms = U.round(ms, 2) } end
    end
  end
  table.sort(out, function(x, y) return x.ms > y.ms end)
  U.truncate(out, 5)
  if getn(out) == 0 then return nil end
  return out
end

-- [[ the once-a-second step ]]

local function Delta(now, last)
  if not last or now < last then return now end
  return now - last
end

-- memOnly: Monitor mode, which reads per-addon memory and nothing else.
local function SampleAddons(s, dt, fps, haveGc, memOnly)
  local c = Compat.caps
  RefreshAddonIndex()
  local t = SessionTime()

  -- CPU
  if not memOnly then
  local cpuSum, topN = 0, 0
  local newTop = {}
  if c.cpuTimes then
    UpdateAddOnCPUUsage()
    s.coverage.cpu = true
  end
  local useProfiler = (not c.cpuTimes) and c.addonProfiler
  if useProfiler then s.coverage.addonProfiler = true end
  local metric = Enum and Enum.AddOnProfilerMetric and Enum.AddOnProfilerMetric.RecentAverageTime or 1

  for k = 1, getn(addonIndex) do
    local ai = addonIndex[k]
    local a = Session.addon(s, ai.name, ai.title)
    local rate = nil
    if c.cpuTimes then
      local cpu = GetAddOnCPUUsage(ai.i)
      rate = Delta(cpu, a.cpuLast) / dt          -- ms per second
      a.cpuLast = cpu
      a.cpuSource = "script"
    elseif useProfiler then
      local ok, ms = pcall(C_AddOnProfiler.GetAddOnMetric, ai.name, metric)
      if ok and ms and fps then rate = ms * fps end -- ms per tick x ticks per second
      a.cpuSource = "profiler"
    end
    if rate then
      if combat then
        a.cSum, a.cN = (a.cSum or 0) + rate, (a.cN or 0) + 1
      else
        a.oSum, a.oN = (a.oSum or 0) + rate, (a.oN or 0) + 1
      end
      a.ring:push(rate)
      a.cpuTotal = a.cpuTotal + rate * dt
      if rate > a.cpuPeak then a.cpuPeak = rate end
      if ai.name ~= "EqDebug" then cpuSum = cpuSum + rate end
      -- keep the five largest for incident attribution
      if rate >= 0.5 and ai.name ~= "EqDebug" then
        if topN < 5 then
          topN = topN + 1
          newTop[topN] = { addon = ai.name, ms = rate, avg = nil }
        else
          local mi = 1
          for q = 2, 5 do if newTop[q].ms < newTop[mi].ms then mi = q end end
          if rate > newTop[mi].ms then newTop[mi] = { addon = ai.name, ms = rate } end
        end
      end
    end
  end
  lastTop, lastTopN = newTop, topN
  if cpuSum > 0 or c.cpuTimes or useProfiler then
    s.totals.luaCpuMs = s.totals.luaCpuMs + cpuSum * dt
    s.totals.luaCpuSeconds = s.totals.luaCpuSeconds + dt
    s.latest.cpu = cpuSum
  end
  end

  -- memory, throttled: UpdateAddOnMemoryUsage walks every object in the state
  if c.addonMemory then
    local interval = s.settingsMemoryInterval or 5
    -- the walk costs a frame or two: Monitor mode, which must not disturb what it measures, takes it rarely
    if memOnly and interval < 15 then interval = 15 end
    local due = (t - lastMemT >= interval) or (memDueAfterGc and t >= memDueAfterGc and t - lastMemT >= 2)
    if due then
      local sinceLast = t - lastMemT
      local afterGc = memDueAfterGc ~= nil
      memDueAfterGc = nil
      lastMemT = t
      UpdateAddOnMemoryUsage()
      s.coverage.perAddonMemory = true
      for k = 1, getn(addonIndex) do
        local ai = addonIndex[k]
        local a = Session.addon(s, ai.name, ai.title)
        local mem = GetAddOnMemoryUsage(ai.i)
        if not a.memFirst then a.memFirst = mem end
        if a.mem and not haveGc and sinceLast > 0 and sinceLast < 100 then
          -- a window without a collection: growth is allocation
          local d = mem - a.mem
          if d > 0 then
            a.allocKB = a.allocKB + d
            a.allocSecs = a.allocSecs + sinceLast
            local rate = d / sinceLast
            if rate > a.allocPeak then a.allocPeak = rate end
          end
        end
        a.mem = mem
        if mem > a.memMax then a.memMax = mem end
        if afterGc then Session.pushRetained(a, t, mem, 120) end
      end
    end
  end

  -- attribute incidents that happened inside this second
  if getn(pendingAttribution) > 0 then
    for i = 1, getn(pendingAttribution) do
      local inc = pendingAttribution[i]
      if lastTopN > 0 then
        local list = {}
        for q = 1, lastTopN do list[q] = { addon = lastTop[q].addon, ms = U.round(lastTop[q].ms, 2) } end
        table.sort(list, function(x, y) return x.ms > y.ms end)
        inc.culprits = list
        inc.attribution = "second"        -- the whole second, not the frame
      else
        inc.attribution = "none"
      end
    end
    pendingAttribution = {}
  end
end

function P.Second(s, dt)
  local c = Compat.caps
  local now = SessionTime()
  local fps = secMs > 0 and (secFrames / (secMs / 1000)) or 0
  local fmin = secMaxMs > 0 and (1000 / secMaxMs) or fps

  -- network: a new latency sample only when the client's value changed
  local lat, bwIn, bwOut = -1, nil, nil
  if c.netStats and s.settingsNetwork ~= false then
    local a, b, l = GetNetStats()
    bwIn, bwOut = a, b
    s.net:read(now, l, a, b)
    s.coverage.network = true
    if s.net.lastValue then lat = s.net.lastValue end
  end

  local mem = lastMem or -1
  local alloc = (c.gcinfo and secMs > 0) and (secAlloc / (secMs / 1000)) or -1
  local cpu = -1

  if P.mode ~= "monitor" then
    SampleAddons(s, dt, fps, secGc > 0)
    if s.latest.cpu then cpu = s.latest.cpu end
  elseif c.addonMemory then
    SampleAddons(s, dt, fps, secGc > 0, true)
  end
  if P.mode == "deep" and E.Deep then E.Deep.Second(s, dt, now) end

  local inc = s.series.pendingInc or 0
  s.series.pendingInc = 0
  s.series:push(now, fps, fmin, secMaxMs, lat, mem, cpu, alloc, secGc, secErr, combat and 1 or 0, inc)

  local tt = s.totals
  tt.seconds = tt.seconds + 1
  if combat then tt.combatSeconds = tt.combatSeconds + 1 end
  if not tt.fpsMin or fps < tt.fpsMin then tt.fpsMin = fps end
  if alloc > 0 then tt.allocKB = tt.allocKB + alloc end
  s.coverage.seconds[P.mode] = s.coverage.seconds[P.mode] + 1
  s.coverage.combat = true
  s.meta.duration = now

  local ovhMs = s.overhead.secondMs
  s.overhead.secondMs = 0
  local L = s.latest
  L.fps, L.frameMs, L.lat, L.latAge = fps, secMs / math.max(secFrames, 1), (lat >= 0 and lat or nil), s.net:age(now)
  L.mem, L.alloc, L.fmin, L.ftmax = mem >= 0 and mem or nil, alloc >= 0 and alloc or nil, fmin, secMaxMs
  L.bwIn, L.bwOut, L.ovhMs, L.t = bwIn, bwOut, ovhMs, now

  secFrames, secMs, secMaxMs, secAlloc, secGc, secErr = 0, 0, 0, 0, 0, 0
  if E.Core and E.Core.OnSecond then E.Core.OnSecond(s, now) end
end

function P.NoteError() secErr = secErr + 1 end

-- [[ control ]]

function P.SetSession(s)
  P.session = s
  s.meta.mode = P.mode
end

local function ResetScratch()
  secFrames, secMs, secMaxMs, secAlloc, secGc, secErr = 0, 0, 0, 0, 0, 0
  allocSinceGc = 0
  secElapsed = 0
  lastMem, lastThr = nil, nil
  lastGcT = 0
  lastMemT = -100
  memDueAfterGc = nil
  pendingAttribution = {}
  lastTop, lastTopN = {}, 0
end

function P.Start(s)
  EnsureDriver()
  Compat.Detect()
  P.session = s
  s.meta.state = "recording"
  s.meta.mode = P.mode
  ResetScratch()
  if Compat.caps.gcinfo then lastMem, lastThr = gcinfo() end
  clockStart = GetTime()
  recordedBefore = 0
  pausedAt = nil
  P.state = "recording"
  s.settingsMemoryInterval = E.db and E.db.settings and E.db.settings.memoryInterval or 5
  s.settingsNetwork = E.db and E.db.settings and E.db.settings.sampleNetwork
  if Compat.caps.addonMemory or Compat.caps.addonCpuApi then
    -- start from clean counters so a leftover total never counts as this session
    if Compat.caps.resetCpu and P.mode ~= "monitor" then ResetCPUUsage() end
  end
  P.driver:Show()
  E.Errors.Install(function(msg, stack) E.Core.OnLuaError(msg, stack) end)
  if E.Messages then E.Messages.Enable(P.mode ~= "monitor") end
  if E.Deep then E.Deep.Apply(P.mode == "deep") end
  Session.addMark(s, 0, "start", "recording started (" .. P.mode .. ")")
end

function P.Pause()
  if P.state ~= "recording" then return false end
  pausedAt = GetTime()
  P.state = "paused"
  if P.session then P.session.meta.state = "paused" end
  if P.driver then P.driver:Hide() end
  if E.Deep then E.Deep.Apply(false) end
  return true
end

function P.Resume()
  if P.state ~= "paused" then return false end
  -- time spent paused does not count: shift the clock origin
  recordedBefore = (pausedAt or clockStart) - clockStart + recordedBefore
  clockStart = GetTime()
  pausedAt = nil
  P.state = "recording"
  if P.session then P.session.meta.state = "recording" end
  -- the frame after a pause is not a spike
  secElapsed = 0
  secFrames, secMs, secMaxMs, secAlloc, secGc, secErr = 0, 0, 0, 0, 0, 0
  if Compat.caps.gcinfo then lastMem, lastThr = gcinfo() end
  if P.session then P.session.spikes:flush() end
  if P.driver then P.driver:Show() end
  if E.Deep then E.Deep.Apply(P.mode == "deep") end
  return true
end

-- Stop collecting and reporting. Installed hooks cannot be removed, so they
-- are switched off by flags and do nothing until the next recording.
function P.Stop()
  if P.state == "idle" then return false end
  local s = P.session
  if s then
    s.spikes:flush()
    s.meta.state = "stopped"
    s.meta.duration = SessionTime()
    Session.addMark(s, s.meta.duration, "stop", "recording stopped")
  end
  P.state = "idle"
  if P.driver then P.driver:Hide() end
  E.Errors.Disable()
  if E.Messages then E.Messages.Enable(false) end
  if E.Deep then E.Deep.Apply(false) end
  return true
end

function P.SetMode(mode)
  local ok = false
  for i = 1, getn(Session.MODES) do if Session.MODES[i] == mode then ok = true end end
  if not ok then return false, "unknown mode" end
  local st = P.ModeStatus(mode)
  if not st.ok then return false, st.notes[1] end
  P.mode = mode
  if P.session then P.session.meta.mode = mode end
  if P.state == "recording" then
    if E.Messages then E.Messages.Enable(mode ~= "monitor") end
    if E.Deep then E.Deep.Apply(mode == "deep") end
    if P.session then
      Session.addMark(P.session, SessionTime(), "mode", "mode: " .. mode)
      if mode ~= "monitor" and Compat.caps.resetCpu then ResetCPUUsage() end
      -- counters restarted: forget the last cumulative values
      for _, a in pairs(P.session.addons) do a.cpuLast = nil end
    end
  end
  return true, st
end

function P.Reset()
  local s = P.session
  if not s then return end
  if Compat.caps.resetCpu then ResetCPUUsage() end
  local fresh = Session.reset(s, E.db and E.db.settings, Compat.WallClock(), P.mode)
  fresh.settingsMemoryInterval = s.settingsMemoryInterval
  fresh.settingsNetwork = s.settingsNetwork
  P.session = fresh
  ResetScratch()
  if Compat.caps.gcinfo then lastMem, lastThr = gcinfo() end
  clockStart = GetTime()
  recordedBefore = 0
  if P.state == "paused" then pausedAt = clockStart end
  if E.Deep then E.Deep.Reset() end
  E.Core.session = fresh
  return fresh
end

-- unit tests drive these
function P._testSeed(t) clockStart = t end

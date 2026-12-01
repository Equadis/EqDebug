-- EqDebug: the session, the single shared data model.
--
-- Everything the profiler measures lands here, and everything that is shown,
-- analysed or exported is read from here. Measurement is separated from
-- analysis (Diagnostics/*) and from presentation (UI/*).

local E = EqDebug
local U = E.Util
local Session = {}
E.Session = Session

Session.MODES = { "monitor", "profile", "deep" }

function Session.defaultSettings()
  return {
    mode = "monitor",
    widget = { shown = true, locked = false, recording = true },
    window = { w = 640, h = 520, point = "CENTER", x = 0, y = 0 },
    graph = { range = 300, metrics = { fps = true, latency = true, memory = true } },
    retention = { maxSessions = 10, maxIncidents = 500, fineSeconds = 7200 },
    thresholds = nil,         -- spike thresholds; nil = defaults
    memoryInterval = 5,       -- s between per-addon memory readings
    autoStart = true,         -- start recording at login
    sampleNetwork = true,
  }
end

local function NewAddonRecord(name, title)
  return {
    name = name, title = title or name, kind = E.CpuAnalysis.kindOf(name),
    mem = nil, memFirst = nil, memMax = 0, retX = {}, retY = {}, retN = 0,
    ring = U.Ring.new(900), cpuPeak = 0, cpuTotal = 0, cpuLast = nil, cpuSource = nil,
    allocKB = 0, allocSecs = 0, allocPeak = 0, spikes = 0, errors = 0, msgs = 0, bytes = 0,
    updateMs = nil, eventMs = nil,
  }
end

function Session.newAddon(name, title)
  return NewAddonRecord(name, title)
end

local seq = 0
function Session.newId(wall)
  seq = seq + 1
  return (wall or 0) * 1000 + U.mod(seq, 1000)
end

function Session.defaultName(wall)
  if wall and wall > 0 and type(date) == "function" then
    return date("%Y-%m-%d %H:%M:%S", wall)
  end
  return "Session " .. seq
end

function Session.new(settings, wall, mode)
  local s = {}
  s.meta = {
    id = Session.newId(wall), created = wall or 0, mode = mode or "monitor",
    name = Session.defaultName(wall), version = E.VERSION, schema = E.SCHEMA,
    duration = 0, state = "idle", saved = false, manualGC = 0,
  }
  local th = settings and settings.thresholds
  local spikeCfg = E.Spikes.defaults()
  if th then
    for k, v in pairs(th) do spikeCfg[k] = v end
  end
  if settings and settings.retention then spikeCfg.maxIncidents = settings.retention.maxIncidents end
  s.spikeCfg = spikeCfg
  s.series = E.Series.new({ fineCap = settings and settings.retention and settings.retention.fineSeconds or 7200 })
  s.spikes = E.Spikes.new(spikeCfg)
  s.net = E.NetAnalysis.new()
  s.errors = E.Errors.new()
  s.gcs = {}                      -- collections, capped
  s.gcTotal = 0
  s.total = { retX = {}, retY = {}, retN = 0 }  -- retained Lua memory after each collection
  s.addons = {}
  s.addonOrder = {}
  s.frames = {}                   -- deep: [key] = record
  s.events = {}
  s.funcs = {}
  s.coverage = { seconds = { monitor = 0, profile = 0, deep = 0 }, cpu = false, perAddonMemory = false,
                 addonProfiler = false, deep = false, network = false, combat = false }
  s.totals = { frames = 0, frameMs = 0, frameMsMax = 0, seconds = 0, combatSeconds = 0, fpsMin = nil,
               allocKB = 0, luaCpuMs = 0, luaCpuSeconds = 0 }
  s.overhead = { ms = 0, frames = 0, secondMs = 0, ui = 0, memKB = nil }
  s.marks = {}                    -- timeline markers: { t, kind, text }
  s.combatSpans = {}              -- { t0, t1 }
  s.latest = {}                   -- most recent second, for the widget
  return s
end

function Session.addon(s, name, title)
  local a = s.addons[name]
  if not a then
    a = NewAddonRecord(name, title)
    s.addons[name] = a
    table.insert(s.addonOrder, name)
  end
  return a
end

-- Remember a retained-memory reading (taken right after a collection) with a
-- bounded history.
function Session.pushRetained(rec, t, kb, cap)
  cap = cap or 120
  if rec.retN >= cap then
    for i = 1, cap - 1 do rec.retX[i], rec.retY[i] = rec.retX[i + 1], rec.retY[i + 1] end
    rec.retN = cap - 1
  end
  rec.retN = rec.retN + 1
  rec.retX[rec.retN], rec.retY[rec.retN] = t, kb
end

function Session.addMark(s, t, kind, text)
  local m = s.marks
  if table.getn(m) >= 300 then table.remove(m, 1) end
  m[table.getn(m) + 1] = { t = t, kind = kind, text = text }
end

function Session.addGc(s, g)
  s.gcTotal = s.gcTotal + 1
  local list = s.gcs
  if table.getn(list) >= 500 then table.remove(list, 1) end
  list[table.getn(list) + 1] = g
end

-- A fresh, empty copy: Reset keeps the recording state but clears statistics.
function Session.reset(s, settings, wall, mode)
  local n = Session.new(settings, wall, mode or s.meta.mode)
  n.meta.state = s.meta.state
  n.meta.name = s.meta.name
  n.meta.id = s.meta.id
  return n
end

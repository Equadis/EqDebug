-- EqDebug: diagnostic report builder.
--
-- The client cannot write ZIP files or arbitrary files. The report is therefore
-- a plain table that is written into SavedVariables (EqDebugDB.report) by the
-- normal save at /reload or logout; the standalone exporter in /Exporter reads
-- it and writes the ZIP. No file API is used or needed, and nothing leaves the
-- game by any other route.
--
-- The report reads the same Model rows the interface shows. Only whitelisted
-- fields are copied, so nothing outside the list below can reach it. Never
-- included: passwords, credentials, tokens, chat or private messages, addon
-- message contents, account, character or realm names. Error text and stack
-- traces pass through Util.sanitize.

local E = EqDebug
local U = E.Util
local Report = {}
E.Report = Report

local getn = table.getn

Report.SCHEMA = 1

local function Num(v, p)
  if type(v) ~= "number" then return nil end
  return U.finite(U.round(v, p or 3))
end

local function Clean(s, n)
  if s == nil then return nil end
  return U.sanitize(s, n or 400)
end

local function SystemInfo(m, s)
  local sys = { schema = Report.SCHEMA, units = {
    time = "seconds since the start of the recording unless stated", frame = "milliseconds", memory = "kilobytes (KB)",
    cpu = "milliseconds of Lua script time per second", latency = "milliseconds", rate = "per second",
  } }
  local c = E.Compat.caps
  local caps = {}
  for i = 1, getn(E.Compat.CAP_NOTES) do
    local key = E.Compat.CAP_NOTES[i][1]
    caps[key] = c[key] and true or false
  end
  caps.classicapi = c.classicapi and true or false
  sys.capabilities = caps
  if type(GetBuildInfo) == "function" then
    local v, b, d, toc = GetBuildInfo()
    sys.client = { version = v, build = b, date = d, interface = toc }
  end
  sys.eqdebug = { version = E.VERSION, schema = E.SCHEMA }
  -- loaded addons: names, versions and sizes; no character data
  local list = {}
  if type(GetNumAddOns) == "function" then
    for i = 1, GetNumAddOns() do
      if IsAddOnLoaded(i) then
        local name, title, notes = GetAddOnInfo(i)
        local ver = type(GetAddOnMetadata) == "function" and GetAddOnMetadata(name, "Version") or nil
        list[getn(list) + 1] = { name = name, title = Clean(title, 80), version = ver }
      end
    end
  end
  sys.addons = list
  sys.mode = s.meta.mode
  return sys
end

local function SeriesRows(s)
  local rows = {}
  local part = s.series:range(-1, 1e12, 3600)
  for i = 1, part.n do
    rows[i] = {
      t = Num(part.t[i], 1), w = Num(part.w[i], 1), fps = Num(part.fps[i], 1), fmin = Num(part.fmin[i], 1),
      ftmax = Num(part.ftmax[i], 2), lat = part.lat[i] >= 0 and Num(part.lat[i], 0) or nil, mem = part.mem[i] >= 0 and Num(part.mem[i], 0) or nil,
      memmax = Num(part.memmax[i], 0), cpu = part.cpu[i] >= 0 and Num(part.cpu[i], 2) or nil,
      alloc = part.alloc[i] >= 0 and Num(part.alloc[i], 1) or nil, gc = part.gc[i], err = part.err[i], combat = part.cmb[i], incidents = part.inc[i],
    }
  end
  return rows
end

-- Build the report. `m` is the Model of `s`.
function Report.Build(s, m, wall)
  local Model = E.Model
  local r = { schema = Report.SCHEMA, kind = "EqDebugReport" }
  local gen = wall or E.Compat.WallClock()
  r.generated = gen
  r.generatedText = E.Compat.Date("%Y-%m-%d %H:%M:%S", gen)
  r.fileName = "EqDebug_Report_" .. E.Compat.Date("%Y-%m-%d_%H-%M-%S", gen) .. ".zip"

  r.manifest = {
    schema = Report.SCHEMA, tool = "EqDebug", toolVersion = E.VERSION, generated = r.generatedText,
    session = { id = s.meta.id, name = Clean(s.meta.name, 60), mode = s.meta.mode, durationSeconds = Num(s.meta.duration, 1) },
    files = { "manifest.json", "summary.txt", "session.json", "addons.csv", "frames.csv", "events.csv", "functions.csv",
              "fps.csv", "latency.csv", "memory.csv", "garbage_collection.csv", "spikes.json", "errors.log", "diagnostics.json", "system.json" },
    privacy = "No passwords, tokens, chat, addon message contents, account, realm or character names are collected. Paths and error text are sanitised.",
  }

  local sum = m.summary
  r.session = {
    schema = Report.SCHEMA, id = s.meta.id, name = Clean(s.meta.name, 60), mode = s.meta.mode, createdWall = s.meta.created,
    durationSeconds = Num(s.meta.duration, 1), frames = sum.frames, fpsAvg = Num(sum.fpsAvg, 1), fpsMedian = Num(sum.fpsMedian, 1),
    fpsMin = Num(sum.fpsMin, 1), fps1Low = Num(sum.fps1Low, 1), frameMsAvg = Num(sum.frameMsAvg, 2), frameMsMax = Num(sum.frameMsMax, 1),
    baselineFps = Num(sum.baselineFps, 1), incidents = sum.incidents, incidentsDropped = sum.incidentsDropped,
    incidentsBySeverity = { moderate = sum.bySeverity[1], high = sum.bySeverity[2], severe = sum.bySeverity[3], freeze = sum.bySeverity[4] },
    gcCount = sum.gcCount, errors = sum.errors, combatSeconds = sum.combatSeconds, luaCpuAvgMsPerSec = Num(sum.luaCpuAvg, 2),
    coverageSeconds = s.coverage.seconds, thresholds = s.spikeCfg,
    manualCollections = s.meta.manualGC, seriesFolded = s.series.folded,
    marks = U.copy(s.marks),
  }

  -- addons.csv rows
  local addons = {}
  for _, name in ipairs(s.addonOrder) do
    local a = s.addons[name]
    local secs = a.ring:toArray()
    local n = a.ring.n
    local avg, med, p95, p99 = nil, nil, nil, nil
    if n > 0 then
      local t = 0
      for i = 1, n do t = t + secs[i] end
      avg = t / n
      med, p95, p99 = U.median(secs, n), U.percentile(secs, 0.95, n), U.percentile(secs, 0.99, n)
    end
    addons[getn(addons) + 1] = {
      name = a.name, title = Clean(a.title, 80), kind = a.kind, cpuSource = a.cpuSource,
      cpuAvgMsPerSec = Num(avg, 3), cpuMedian = Num(med, 3), cpuP95 = Num(p95, 3), cpuP99 = Num(p99, 3), cpuPeak = Num(a.cpuPeak, 3),
      cpuTotalMs = Num(a.cpuTotal, 1), memKB = Num(a.mem, 1), memFirstKB = Num(a.memFirst, 1), memMaxKB = Num(a.memMax, 1),
      allocKBPerSec = a.allocSecs > 0 and Num(a.allocKB / a.allocSecs, 2) or nil, allocPeakKBPerSec = Num(a.allocPeak, 2),
      retainedReadings = a.retN, spikeInvolvement = a.spikes, messages = a.msgs, messageBytes = a.bytes,
    }
  end
  table.sort(addons, function(x, y) return (x.cpuTotalMs or 0) > (y.cpuTotalMs or 0) end)
  r.addons = addons

  local frames = {}
  for _, f in pairs(s.frames) do
    frames[getn(frames) + 1] = { name = Clean(f.name, 80), owner = f.owner or "FrameXML", cpuMs = Num(f.cpu, 2), calls = f.calls,
      cpuMsPerSec = Num(f.cpuRate, 3), callsPerSec = Num(f.callRate, 1), allocKB = Num(f.alloc, 1) }
  end
  table.sort(frames, function(a, b) return (a.cpuMs or 0) > (b.cpuMs or 0) end)
  for i = 151, getn(frames) do frames[i] = nil end
  r.frames = frames

  local events = {}
  for _, e in pairs(s.events) do
    events[getn(events) + 1] = { name = e.name, fires = e.fires, dispatches = e.dispatches, cpuMs = Num(e.cpu, 2),
      cpuMsPerSec = Num(e.cpuRate, 3), firesPerSec = Num(e.fireRate, 1), listeners = e.listeners, allocKB = Num(e.alloc, 1) }
  end
  table.sort(events, function(a, b) return (a.fires or 0) > (b.fires or 0) end)
  for i = 101, getn(events) do events[i] = nil end
  r.events = events

  local funcs = {}
  for _, f in pairs(s.funcs) do
    funcs[getn(funcs) + 1] = { name = f.name, owner = f.owner or "FrameXML", cpuExclusiveMs = Num(f.cpu, 2), cpuInclusiveMs = Num(f.incl, 2),
      calls = f.calls, cpuMsPerSec = Num(f.cpuRate, 3), callsPerSec = Num(f.callRate, 1) }
  end
  table.sort(funcs, function(a, b) return (a.cpuExclusiveMs or 0) > (b.cpuExclusiveMs or 0) end)
  for i = 151, getn(funcs) do funcs[i] = nil end
  r.functions = funcs

  r.fps = SeriesRows(s)

  local lat = {}
  for i = 1, s.net.n do lat[i] = { t = Num(s.net.t[i], 1), latencyMs = Num(s.net.v[i], 0) } end
  r.latency = { samples = lat, summary = m.net, bandwidthInMax = Num(s.net.bwInMax, 1), bandwidthOutMax = Num(s.net.bwOutMax, 1),
                lastReadingAgeSeconds = Num(s.net:age(s.meta.duration or 0), 1), addonMessages = s.net.commMsgs, addonMessageBytes = s.net.commBytes,
                note = "Latency is stored only when the client's value changes. Message contents are never stored." }

  local ret = {}
  for i = 1, s.total.retN do ret[i] = { t = Num(s.total.retX[i], 1), retainedKB = Num(s.total.retY[i], 0) } end
  r.memory = { luaKB = Num(sum.memKB, 0), retainedAfterCollection = ret }

  local gcs = {}
  for i = 1, getn(s.gcs) do
    local g = s.gcs[i]
    gcs[i] = { t = Num(g.t, 1), freedKB = Num(g.freed, 1), preKB = Num(g.preKB, 0), postKB = Num(g.postKB, 0),
      allocatedSinceLastKB = Num(g.allocSince, 1), intervalSeconds = Num(g.interval, 2), frameMs = Num(g.ms, 2),
      manual = g.manual and true or false, nearSpike = g.spike and true or false }
  end
  r.gc = { total = s.gcTotal, collections = gcs, summary = m.gc }

  local spikes = {}
  local names = { "moderate", "high", "severe", "freeze" }
  for i = 1, getn(s.spikes.list) do
    local inc = s.spikes.list[i]
    local sp = { index = i, t = Num(inc.t, 2), severity = names[inc.sev], peakFrameMs = Num(inc.peak, 1), durationMs = Num(inc.ms, 1),
      frames = inc.frames, baselineFps = Num(inc.baseline, 1), fpsBefore = Num(inc.fpsBefore, 1), fpsAfter = Num(inc.fpsAfter, 1),
      combat = inc.combat and true or false, latencyMs = inc.lat, latencyAgeSeconds = Num(inc.latAge, 1), luaMemoryKB = Num(inc.memKB, 0),
      gcInsideFrame = inc.gcContained and true or false, gcWithinOneSecond = inc.gcNear and true or false,
      attribution = inc.attribution or "none", mode = inc.mode, contributors = inc.culprits, events = inc.events,
      framesBeforeMs = inc.preMs }
    spikes[i] = sp
  end
  r.spikes = { incidents = spikes, dropped = s.spikes.dropped }

  local errs = s.errors:export(100)
  local elog = {}
  for i = 1, getn(errs) do
    local e = errs[i]
    elog[i] = { message = Clean(e.msg, 300), count = e.count, firstSeconds = e.first, lastSeconds = e.last, addon = e.addon,
      stack = Clean(e.stack, 600), incidents = e.incidents }
  end
  r.errors = { list = elog, total = s.errors.total, notStored = s.errors.overflow }

  -- diagnostics.json is the Model itself
  local rows = {}
  for i = 1, getn(m.rows) do
    local row = m.rows[i]
    local ev = {}
    for q = 1, getn(row.evidence) do ev[q] = Clean(row.evidence[q], 400) end
    rows[i] = {
      id = row.id, category = row.category, source = row.source, issue = Clean(row.issue, 200), severity = row.severity,
      severityName = E.Model.SEVERITY_NAMES[row.severity], confidence = row.confidence, score = Num(row.score, 1),
      impact = Num(row.impact, 3), impactText = row.impactText, trend = Num(row.trend, 3), scope = row.scope,
      evidence = ev, action = row.action, incidents = row.incidents,
    }
  end
  r.diagnostics = { schema = Report.SCHEMA, rows = rows, counts = m.counts, notes = m.notes, limitations = m.limits, coverage = m.coverage }

  r.summary = Model.SummaryLines(m, s)
  for i = 1, getn(r.summary) do r.summary[i] = Clean(r.summary[i], 400) end
  r.system = SystemInfo(m, s)
  return r
end

-- The analysed part of a report, stored with every saved session so the
-- exporter can produce a report from any saved session.
function Report.Diag(s, m)
  local r = Report.Build(s, m, nil)
  return { diagnostics = r.diagnostics, summary = r.summary, system = r.system, latencySummary = r.latency.summary,
           gcSummary = r.gc.summary, session = r.session }
end

function Report.Prepare(db, s, m, wall)
  local report = Report.Build(s, m, wall)
  db.report = report
  return report
end

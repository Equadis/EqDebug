-- EqDebug: SavedVariables, sessions, retention and migration.
--
-- EqDebugDB is versioned. Sessions are packed into plain tables (numbers,
-- strings, booleans, arrays and string-keyed tables only), series are thinned to
-- a bounded row count, and incidents are kept whole regardless of how the
-- samples were thinned. The game writes SavedVariables only at logout or
-- /reload: data not yet written is lost if the client crashes first.

local E = EqDebug
local U = E.Util
local Store = {}
E.Store = Store

local getn = table.getn

Store.SCHEMA = 1
Store.SAVE_ROWS = 1800          -- series rows kept per saved session

-- [[ migration ]]
-- Each function upgrades from schema n to n + 1 and must be safe to run twice.
local MIGRATIONS = {}

-- 0 -> 1: the first release. A table with no schema is either empty or the
-- flat shape of a pfDebug-style database ({ widget = true }).
MIGRATIONS[0] = function(db)
  local widgetShown = db.widget
  db.widget = nil
  db.settings = db.settings or E.Session.defaultSettings()
  if widgetShown ~= nil then db.settings.widget.shown = widgetShown and true or false end
  db.sessions = db.sessions or {}
  db.schema = 1
end

function Store.Migrate(db)
  if type(db) ~= "table" then db = {} end
  local v = db.schema
  if type(v) ~= "number" then v = 0 end
  if v > Store.SCHEMA then
    -- written by a newer EqDebug: keep the data, change nothing
    db.readOnlyNewer = true
    return db
  end
  while v < Store.SCHEMA do
    local fn = MIGRATIONS[v]
    if not fn then break end
    fn(db)
    v = db.schema or (v + 1)
  end
  -- fill in any setting added since the file was written
  local d = E.Session.defaultSettings()
  db.settings = db.settings or {}
  local function Fill(dst, src)
    for k, val in pairs(src) do
      if dst[k] == nil then
        dst[k] = U.copy(val)
      elseif type(val) == "table" and type(dst[k]) == "table" then
        Fill(dst[k], val)
      end
    end
  end
  Fill(db.settings, d)
  db.sessions = db.sessions or {}
  return db
end

-- [[ packing ]]

local function Round(v, p)
  if type(v) ~= "number" then return v end
  return U.round(v, p or 2)
end

local function RoundArray(arr, n, p)
  local out = {}
  for i = 1, n do out[i] = Round(arr[i], p) end
  return out
end

local function Top(map, n, weight)
  local arr = {}
  for k, v in pairs(map) do arr[getn(arr) + 1] = v end
  table.sort(arr, function(a, b) return weight(a) > weight(b) end)
  for i = n + 1, getn(arr) do arr[i] = nil end
  return arr
end

local function PackIncident(inc)
  local o = {}
  for k, v in pairs(inc) do
    if k == "preMs" then
      o.preMs = RoundArray(v, getn(v), 1)
    elseif type(v) == "number" then
      o[k] = Round(v, 3)
    elseif type(v) == "table" or type(v) == "string" or type(v) == "boolean" then
      o[k] = U.copy(v)
    end
  end
  return o
end

function Store.Pack(s, rows)
  local p = { schema = Store.SCHEMA, version = E.VERSION }
  p.meta = U.copy(s.meta)
  p.spikeCfg = U.copy(s.spikeCfg)

  -- thin the series to a bounded number of rows; spikes survive (worst wins)
  local part = s.series:range(-1, 1e12, rows or Store.SAVE_ROWS)
  local cols = {}
  for _, c in ipairs(E.Series.COLS) do
    local a = {}
    for i = 1, part.n do a[i] = Round(part[c[1]][i], 3) end
    cols[c[1]] = a
  end
  p.series = { n = part.n, bucket = s.series.bucket, folded = s.series.folded, cols = cols }

  p.incidents = {}
  for i = 1, getn(s.spikes.list) do p.incidents[i] = PackIncident(s.spikes.list[i]) end
  p.incidentsDropped = s.spikes.dropped
  p.baselineMs = s.spikes.baseline

  local gl = {}
  local first = math.max(1, getn(s.gcs) - 199)
  for i = first, getn(s.gcs) do
    local g = s.gcs[i]
    gl[getn(gl) + 1] = { t = Round(g.t, 2), freed = Round(g.freed, 1), preKB = Round(g.preKB, 0), postKB = Round(g.postKB, 0),
      allocSince = Round(g.allocSince, 1), interval = Round(g.interval, 2), ms = Round(g.ms, 2),
      baselineMs = Round(g.baselineMs, 2), manual = g.manual or false, spike = g.spike or false }
  end
  p.gcs = gl
  p.gcTotal = s.gcTotal
  p.total = { retX = RoundArray(s.total.retX, s.total.retN, 1), retY = RoundArray(s.total.retY, s.total.retN, 0), retN = s.total.retN }
  p.errors = { list = s.errors:export(100), total = s.errors.total, overflow = s.errors.overflow }
  p.net = { t = RoundArray(s.net.t, s.net.n, 1), v = RoundArray(s.net.v, s.net.n, 0), n = s.net.n,
            comms = U.copy(s.net.comms), commMsgs = s.net.commMsgs, commBytes = s.net.commBytes,
            bwInMax = s.net.bwInMax, bwOutMax = s.net.bwOutMax, lastChange = s.net.lastChange, lastValue = s.net.lastValue }

  p.addons = {}
  local top = Top(s.addons, 150, function(a) return (a.cpuTotal or 0) + (a.mem or 0) / 100 end)
  for i = 1, getn(top) do
    local a = top[i]
    local secs = a.ring:toArray()
    local keep = {}
    local from = math.max(1, a.ring.n - 299)
    for q = from, a.ring.n do keep[getn(keep) + 1] = Round(secs[q], 2) end
    p.addons[i] = {
      name = a.name, title = a.title, kind = a.kind, mem = Round(a.mem, 1), memFirst = Round(a.memFirst, 1),
      memMax = Round(a.memMax, 1), retX = RoundArray(a.retX, a.retN, 1), retY = RoundArray(a.retY, a.retN, 0), retN = a.retN,
      secs = keep, cpuPeak = Round(a.cpuPeak, 2), cpuTotal = Round(a.cpuTotal, 1), cpuSource = a.cpuSource,
      allocKB = Round(a.allocKB, 1), allocSecs = Round(a.allocSecs, 1), allocPeak = Round(a.allocPeak, 1),
      spikes = a.spikes, msgs = a.msgs, bytes = a.bytes, cSum = Round(a.cSum, 1), cN = a.cN, oSum = Round(a.oSum, 1), oN = a.oN,
    }
  end

  local function PackMap(map, n, weight, fields)
    local arr = Top(map, n, weight)
    local out = {}
    for i = 1, getn(arr) do
      local o = {}
      for _, f in ipairs(fields) do o[f] = arr[i][f] end
      if arr[i].events then
        o.events = {}
        for en, fe in pairs(arr[i].events) do o.events[en] = { count = fe.count, cpu = Round(fe.cpu, 2), alloc = Round(fe.alloc, 1) } end
      end
      out[i] = o
    end
    return out
  end
  p.frames = PackMap(s.frames, 100, function(r) return r.cpu + r.alloc / 100 end, { "name", "owner", "cpu", "calls", "alloc", "cpuRate", "callRate" })
  p.events = PackMap(s.events, 60, function(r) return r.fires end, { "name", "fires", "dispatches", "cpu", "alloc", "fireRate", "cpuRate", "listeners" })
  p.funcs = PackMap(s.funcs, 100, function(r) return r.cpu end, { "name", "owner", "cpu", "incl", "calls", "cpuRate", "callRate" })
  for _, list in ipairs({ p.frames, p.events, p.funcs }) do
    for i = 1, getn(list) do
      for k, v in pairs(list[i]) do
        if type(v) == "number" then list[i][k] = Round(v, 3) end
      end
    end
  end

  p.coverage = U.copy(s.coverage)
  p.totals = U.copy(s.totals)
  p.overhead = U.copy(s.overhead)
  p.marks = U.copy(s.marks)
  p.combatSpans = U.copy(s.combatSpans)
  p.meta.saved = true
  return p
end

-- Build a live-shaped session from a pack, for viewing, comparing and reports.
function Store.Unpack(p)
  local Session = E.Session
  local s = Session.new(nil, p.meta and p.meta.created or 0, p.meta and p.meta.mode)
  s.meta = U.copy(p.meta)
  s.spikeCfg = U.copy(p.spikeCfg or E.Spikes.defaults())
  s.series = E.Series.import(p.series)
  s.spikes = E.Spikes.new(s.spikeCfg)
  s.spikes.list = U.copy(p.incidents or {})
  s.spikes.dropped = p.incidentsDropped or 0
  s.spikes.baseline = p.baselineMs
  s.gcs = U.copy(p.gcs or {})
  s.gcTotal = p.gcTotal or getn(s.gcs)
  s.total = { retX = U.copy(p.total and p.total.retX or {}), retY = U.copy(p.total and p.total.retY or {}), retN = p.total and p.total.retN or 0 }

  s.errors = E.Errors.new()
  local el = p.errors and p.errors.list or {}
  for i = 1, getn(el) do
    local e = U.copy(el[i])
    e.incidents = e.incidents or {}
    s.errors.list[i] = e
    s.errors.byKey[e.msg] = e
  end
  s.errors.total = p.errors and p.errors.total or 0
  s.errors.overflow = p.errors and p.errors.overflow or 0

  s.net = E.NetAnalysis.new()
  local pn = p.net or {}
  s.net.n = pn.n or 0
  for i = 1, s.net.n do s.net.t[i], s.net.v[i] = pn.t[i], pn.v[i] end
  s.net.comms = U.copy(pn.comms or {})
  s.net.commMsgs, s.net.commBytes = pn.commMsgs or 0, pn.commBytes or 0
  s.net.bwInMax, s.net.bwOutMax = pn.bwInMax or 0, pn.bwOutMax or 0
  s.net.lastChange, s.net.lastValue = pn.lastChange, pn.lastValue

  s.addons, s.addonOrder = {}, {}
  for i = 1, getn(p.addons or {}) do
    local pa = p.addons[i]
    local a = Session.addon(s, pa.name, pa.title)
    a.kind = pa.kind or a.kind
    a.mem, a.memFirst, a.memMax = pa.mem, pa.memFirst, pa.memMax or 0
    a.retX, a.retY, a.retN = U.copy(pa.retX or {}), U.copy(pa.retY or {}), pa.retN or 0
    for q = 1, getn(pa.secs or {}) do a.ring:push(pa.secs[q]) end
    a.cpuPeak, a.cpuTotal, a.cpuSource = pa.cpuPeak or 0, pa.cpuTotal or 0, pa.cpuSource
    a.allocKB, a.allocSecs, a.allocPeak = pa.allocKB or 0, pa.allocSecs or 0, pa.allocPeak or 0
    a.spikes, a.msgs, a.bytes = pa.spikes or 0, pa.msgs or 0, pa.bytes or 0
    a.cSum, a.cN, a.oSum, a.oN = pa.cSum, pa.cN, pa.oSum, pa.oN
  end

  s.frames, s.events, s.funcs = {}, {}, {}
  for i = 1, getn(p.frames or {}) do
    local f = U.copy(p.frames[i])
    f.events = f.events or {}
    f.cpuRate, f.callRate, f.allocRate = f.cpuRate or 0, f.callRate or 0, f.allocRate or 0
    s.frames[f.name .. "|" .. (f.owner or "FrameXML")] = f
  end
  for i = 1, getn(p.events or {}) do s.events[p.events[i].name] = U.copy(p.events[i]) end
  for i = 1, getn(p.funcs or {}) do s.funcs[p.funcs[i].name] = U.copy(p.funcs[i]) end
  s.coverage = U.copy(p.coverage or s.coverage)
  s.totals = U.copy(p.totals or s.totals)
  s.overhead = U.copy(p.overhead or s.overhead)
  s.marks = U.copy(p.marks or {})
  s.combatSpans = U.copy(p.combatSpans or {})
  s.latest = {}
  return s
end

-- [[ the session list ]]

function Store.Estimate(v, depth)
  -- number of stored leaves, a proxy for SavedVariables size
  depth = depth or 0
  if type(v) ~= "table" then return 1 end
  if depth > 8 then return 0 end
  local n = 0
  for k, x in pairs(v) do n = n + 1 + Store.Estimate(x, depth + 1) end
  return n
end

function Store.Save(db, s, retention, diag)
  local pack = Store.Pack(s)
  pack.diag = diag     -- analysis rows and summary, so the exporter needs no Lua
  retention = retention or (db.settings and db.settings.retention) or E.Session.defaultSettings().retention
  -- replace an earlier save of the same session
  for i = 1, getn(db.sessions) do
    if db.sessions[i].meta.id == s.meta.id then
      table.remove(db.sessions, i)
      break
    end
  end
  table.insert(db.sessions, pack)
  s.meta.saved = true
  Store.Prune(db, retention)
  return pack
end

function Store.Prune(db, retention)
  local max = retention.maxSessions or 10
  local removed = 0
  while getn(db.sessions) > max do
    table.remove(db.sessions, 1)
    removed = removed + 1
  end
  return removed
end

function Store.List(db)
  local out = {}
  for i = getn(db.sessions), 1, -1 do
    local m = db.sessions[i].meta
    out[getn(out) + 1] = { index = i, id = m.id, name = m.name, created = m.created, duration = m.duration, mode = m.mode,
                           incidents = getn(db.sessions[i].incidents or {}) }
  end
  return out
end

local function Find(db, id)
  for i = 1, getn(db.sessions) do
    if db.sessions[i].meta.id == id then return i end
  end
  return nil
end

function Store.Rename(db, id, name)
  local i = Find(db, id)
  if not i then return false end
  name = U.trim(name or "")
  if name == "" then return false end
  db.sessions[i].meta.name = string.sub(name, 1, 60)
  return true
end

function Store.Delete(db, id)
  local i = Find(db, id)
  if not i then return false end
  table.remove(db.sessions, i)
  return true
end

function Store.Get(db, id)
  local i = Find(db, id)
  if not i then return nil end
  return db.sessions[i]
end

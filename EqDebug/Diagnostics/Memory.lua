-- EqDebug: memory analysis. Pure functions; the profiler feeds them points.
--
-- A "retained point" is a memory reading taken just after a garbage collection
-- finished. Growth across such points is memory the collector could not free,
-- which is what a leak is. High memory, rising memory between collections and
-- a large allocation rate are NOT leaks and are reported under other classes.

local E = EqDebug
local U = E.Util
local M = {}
E.MemoryAnalysis = M

function M.defaults()
  return {
    initWindow = 120,        -- s of session time treated as addon start-up
    minCycles = 6,           -- retained points needed to call a leak
    minSpan = 180,           -- s the points must cover
    minSlope = 10,           -- KB per minute of retained growth
    minGrowth = 100,         -- KB of retained growth
    minPosFrac = 0.75,       -- share of steps that grew
    minR2 = 0.6,
    plateauRatio = 0.25,     -- late slope / early slope below this = a cache
    highMemoryKB = 20480,    -- "high but stable" threshold for one addon
    churnModerate = 200,     -- KB/s allocated
    churnHigh = 1000,
    gcFrequent = 5,          -- median seconds between collections that is "frequent"
  }
end

-- xs: session seconds, ys: KB retained after a collection (arrays, n points)
-- Returns a table; `class` is one of:
--   "leak" "cache" "init" "stable" "insufficient"
function M.classify(xs, ys, n, cfg)
  cfg = cfg or M.defaults()
  local r = { class = "insufficient", confidence = "inconclusive", cycles = n or 0, evidence = {} }
  if not n or n < 2 then
    r.evidence[1] = "Fewer than two collections were observed."
    return r
  end

  -- drop start-up points
  local px, py, m = {}, {}, 0
  for i = 1, n do
    if xs[i] >= cfg.initWindow then
      m = m + 1
      px[m], py[m] = xs[i], ys[i]
    end
  end
  r.cycles = m
  r.firstKB = ys[1]
  r.lastKB = ys[n]
  r.startup = n - m

  if m < 3 then
    local g = ys[n] - ys[1]
    if g > cfg.minGrowth and xs[n] < cfg.initWindow then
      r.class = "init"
      r.confidence = "likely"
      r.growthKB = g
      r.evidence[1] = "Growth of " .. U.kb(g) .. " happened during the first " .. cfg.initWindow .. " s, which is normal start-up."
    else
      r.evidence[1] = m .. " collection(s) after start-up; at least " .. cfg.minCycles .. " are needed."
    end
    return r
  end

  local slope, _, r2 = U.linreg(px, py, m)       -- KB per second
  local perMin = slope * 60
  local span = px[m] - px[1]
  local first, last = (py[1] + py[2]) / 2, (py[m] + py[m - 1]) / 2
  local growth = last - first
  local up = 0
  for i = 2, m do
    if py[i] > py[i - 1] - 1 then up = up + 1 end
  end
  local posFrac = up / (m - 1)

  -- early and late halves
  local h = math.floor(m / 2)
  local sEarly = U.linreg(px, py, h) or 0
  local lx, ly = {}, {}
  for i = h + 1, m do
    lx[i - h], ly[i - h] = px[i], py[i]
  end
  local sLate = U.linreg(lx, ly, m - h) or 0

  r.slopeKBMin = perMin
  r.growthKB = growth
  r.r2 = r2
  r.posFrac = posFrac
  r.spanSec = span
  r.lateSlopeKBMin = sLate * 60
  r.earlySlopeKBMin = sEarly * 60

  local ev = r.evidence
  ev[1] = string.format("%d retained readings over %s", m, U.duration(span))
  ev[2] = string.format("retained growth %s (%s per minute, r2 %.2f)", U.kb(growth), U.kb(perMin), r2)
  ev[3] = string.format("%.0f%% of the steps between collections grew", posFrac * 100)

  if growth < cfg.minGrowth or perMin < cfg.minSlope then
    if last >= cfg.highMemoryKB then
      r.class = "stable"
      r.confidence = "measured"
      ev[4] = "Memory is high but retained memory is not growing."
    else
      r.class = "stable"
      r.confidence = "measured"
      ev[4] = "Retained memory is flat."
    end
    return r
  end

  -- grew: a plateau is a cache, a steady climb is a leak
  if sEarly > 0 and sLate < sEarly * cfg.plateauRatio then
    r.class = "cache"
    r.confidence = "likely"
    ev[4] = string.format("Growth slowed from %s to %s per minute: it looks like a cache filling up.", U.kb(sEarly * 60), U.kb(sLate * 60))
    return r
  end

  local strong = m >= cfg.minCycles and span >= cfg.minSpan and posFrac >= cfg.minPosFrac and r2 >= cfg.minR2
  if strong then
    r.class = "leak"
    if m >= cfg.minCycles + 2 and r2 >= 0.8 and span >= 600 then
      r.confidence = "likely"
      r.strong = true
    else
      r.confidence = "likely"
    end
    ev[4] = "Retained memory kept rising across " .. m .. " collections. A suspected leak, not a proven one: a cache with a long fill time looks the same."
  else
    r.class = "leak"
    r.confidence = "inconclusive"
    ev[4] = string.format("Memory is rising but the evidence is thin (need %d readings over %s, r2 %.1f and %.0f%% rising steps).",
      cfg.minCycles, U.duration(cfg.minSpan), cfg.minR2, cfg.minPosFrac * 100)
  end
  return r
end

-- Collections: list of { t, freed, preKB, postKB, allocSince, ms, baselineMs, spike }
-- Returns frequency, reclaimed memory, allocation rate and spike correlation.
function M.gcSummary(gcs, spanSec, cfg)
  cfg = cfg or M.defaults()
  local n = table.getn(gcs)
  local s = { count = n }
  if n == 0 or not spanSec or spanSec <= 0 then return s end
  local freed, alloc, allocT, spikes, manual = 0, 0, 0, 0, 0
  local intervals = {}
  local contained = {}
  for i = 1, n do
    local g = gcs[i]
    freed = freed + (g.freed or 0)
    if g.manual then manual = manual + 1 end
    if g.allocSince and g.interval and g.interval > 0 then
      alloc = alloc + g.allocSince
      allocT = allocT + g.interval
    end
    if i > 1 then intervals[table.getn(intervals) + 1] = gcs[i].t - gcs[i - 1].t end
    if g.spike then spikes = spikes + 1 end
    if g.ms and g.baselineMs then
      contained[table.getn(contained) + 1] = g.ms - g.baselineMs
    end
  end
  s.perMin = n / (spanSec / 60)
  s.avgFreedKB = freed / n
  s.totalFreedKB = freed
  s.manual = manual
  s.allocRateKBs = allocT > 0 and (alloc / allocT) or nil
  s.medianInterval = U.median(intervals)
  s.spikeCorrelated = spikes
  s.containedExcessMs = U.median(contained)
  s.frequent = s.medianInterval and s.medianInterval < cfg.gcFrequent or false
  return s
end

-- Allocation churn of one source: high allocation, small retained growth.
function M.churnLevel(allocKBs, cfg)
  cfg = cfg or M.defaults()
  if not allocKBs then return 0 end
  if allocKBs >= cfg.churnHigh then return 3 end
  if allocKBs >= cfg.churnModerate then return 2 end
  if allocKBs >= cfg.churnModerate / 4 then return 1 end
  return 0
end

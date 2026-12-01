-- EqDebug: compare two sessions, typically with and without a suspected addon.
--
-- The comparison reports differences and says how much data supports them. It
-- never concludes that an addon is the cause: a single pair of recordings is
-- two samples of a noisy system, so the verdict is worded as "differs" with the
-- size of the gap.

local E = EqDebug
local U = E.Util
local Compare = {}
E.Compare = Compare

local getn = table.getn

local function Pct(a, b)
  if not a or not b or a == 0 then return nil end
  return (b - a) / a * 100
end

-- ma, mb: Models of the two sessions; sa, sb: the sessions. A is the baseline.
function Compare.Run(ma, mb, sa, sb, cfg)
  cfg = cfg or { fpsPct = 5, cpuMs = 1, memKB = 2048 }
  local r = { metrics = {}, addons = {}, verdict = {}, caution = {} }
  local function Metric(name, a, b, fmt, higherBetter)
    local d = (a and b) and (b - a) or nil
    r.metrics[getn(r.metrics) + 1] = { name = name, a = a, b = b, delta = d, pct = Pct(a, b), text = fmt, higherBetter = higherBetter }
  end
  local A, B = ma.summary, mb.summary
  Metric("Average fps", A.fpsAvg, B.fpsAvg, "fps", true)
  Metric("Median fps", A.fpsMedian, B.fpsMedian, "fps", true)
  Metric("1% low fps", A.fps1Low, B.fps1Low, "fps", true)
  Metric("Average frame time", A.frameMsAvg, B.frameMsAvg, "ms", false)
  Metric("Longest frame", A.frameMsMax, B.frameMsMax, "ms", false)
  Metric("Incidents", A.incidents, B.incidents, "count", false)
  Metric("Severe or freeze incidents", (A.bySeverity[3] or 0) + (A.bySeverity[4] or 0), (B.bySeverity[3] or 0) + (B.bySeverity[4] or 0), "count", false)
  Metric("Lua CPU per second", A.luaCpuAvg, B.luaCpuAvg, "ms", false)
  Metric("Lua errors", A.errors, B.errors, "count", false)
  Metric("Garbage collections", A.gcCount, B.gcCount, "count", false)

  -- per addon CPU and memory
  local seen = {}
  local function Avg(s, name)
    local a = s.addons[name]
    if not a or a.ring.n == 0 then return nil end
    local arr = a.ring:toArray()
    local t = 0
    for i = 1, a.ring.n do t = t + arr[i] end
    return t / a.ring.n
  end
  local names = {}
  for k in pairs(sa.addons) do seen[k] = true; names[getn(names) + 1] = k end
  for k in pairs(sb.addons) do if not seen[k] then names[getn(names) + 1] = k end end
  for i = 1, getn(names) do
    local n = names[i]
    local ca, cb = Avg(sa, n), Avg(sb, n)
    local ma2, mb2 = sa.addons[n] and sa.addons[n].mem, sb.addons[n] and sb.addons[n].mem
    local present = (sa.addons[n] and 1 or 0) + (sb.addons[n] and 1 or 0)
    r.addons[getn(r.addons) + 1] = {
      name = n, cpuA = ca, cpuB = cb, cpuDelta = (ca and cb) and (cb - ca) or ((cb or 0) - (ca or 0)),
      memA = ma2, memB = mb2, memDelta = (ma2 and mb2) and (mb2 - ma2) or nil, onlyIn = (present == 1) and (sa.addons[n] and "A" or "B") or nil,
    }
  end
  table.sort(r.addons, function(x, y) return math.abs(x.cpuDelta or 0) > math.abs(y.cpuDelta or 0) end)

  -- verdicts
  local V = r.verdict
  local fa, fb = A.fpsAvg, B.fpsAvg
  if fa and fb then
    local p = Pct(fa, fb)
    if p and math.abs(p) >= cfg.fpsPct then
      V[getn(V) + 1] = string.format("Average fps differs by %+.1f%% (%s to %s).", p, U.fps(fa), U.fps(fb))
    else
      V[getn(V) + 1] = string.format("Average fps is within %.0f%% (%s and %s).", cfg.fpsPct, U.fps(fa), U.fps(fb))
    end
  end
  local ia, ib = A.incidents or 0, B.incidents or 0
  if ia ~= ib then V[getn(V) + 1] = string.format("Frame-time incidents: %d in A, %d in B.", ia, ib) end
  for i = 1, math.min(getn(r.addons), 5) do
    local a = r.addons[i]
    if a.onlyIn then
      V[getn(V) + 1] = a.name .. " appears only in session " .. a.onlyIn .. "."
    elseif a.cpuDelta and math.abs(a.cpuDelta) >= cfg.cpuMs then
      V[getn(V) + 1] = string.format("%s CPU differs by %+.1f ms per second.", a.name, a.cpuDelta)
    end
  end
  local da = (sa.meta.duration or 0)
  local db = (sb.meta.duration or 0)
  if math.min(da, db) < 120 then
    r.caution[getn(r.caution) + 1] = "At least one recording is shorter than two minutes; differences may be noise."
  end
  if sa.meta.mode ~= sb.meta.mode then
    r.caution[getn(r.caution) + 1] = "The recordings used different modes (" .. tostring(sa.meta.mode) .. " and " .. tostring(sb.meta.mode) .. "); CPU and memory are not comparable."
  end
  if math.abs(da - db) > math.max(da, db) * 0.5 then
    r.caution[getn(r.caution) + 1] = "The recordings differ greatly in length."
  end
  r.caution[getn(r.caution) + 1] = "Two recordings are two samples of a variable game. A difference suggests an effect; it does not prove one. Repeat the pair to be sure."
  return r
end

-- EqDebug: graph data. Pure: turns a series into the columns a graph draws.
--
-- A graph has a fixed number of columns. Reducing a long recording to that many
-- columns uses Series:range, which folds rows with "worst wins" rules (lowest
-- fps, longest frame, highest latency and CPU), so one severe spike is still a
-- visible column after an hour of data is squeezed into 150 pixels.

local E = EqDebug
local U = E.Util
local G = {}
E.GraphData = G

local getn = table.getn

-- key = column of the series; the bar is drawn from `col`, the optional tick
-- from `tick`. worst = "low" when a low value is the bad one (fps).
G.METRICS = {
  { key = "fps",     label = "FPS",         col = "fps",    tick = "fmin",   worst = "low",  unit = "fps", color = { 0.35, 0.85, 0.45 } },
  { key = "frame",   label = "Frame time",  col = "ftmax",  tick = nil,      worst = "high", unit = "ms",  color = { 0.95, 0.65, 0.20 } },
  { key = "latency", label = "Latency",     col = "lat",    tick = nil,      worst = "high", unit = "ms",  color = { 0.40, 0.65, 1.00 }, missing = true },
  { key = "cpu",     label = "Lua CPU",     col = "cpu",    tick = nil,      worst = "high", unit = "ms/s", color = { 0.90, 0.45, 0.85 }, missing = true },
  { key = "memory",  label = "Lua memory",  col = "mem",    tick = "memmax", worst = "high", unit = "KB",  color = { 0.55, 0.80, 0.95 } },
  { key = "alloc",   label = "Allocation",  col = "alloc",  tick = nil,      worst = "high", unit = "KB/s", color = { 0.85, 0.80, 0.35 }, missing = true },
  { key = "gc",      label = "Collections", col = "gc",     tick = nil,      worst = "high", unit = "",    color = { 0.80, 0.80, 0.80 } },
  { key = "errors",  label = "Lua errors",  col = "err",    tick = nil,      worst = "high", unit = "",    color = { 1.00, 0.35, 0.35 } },
}

function G.metric(key)
  for i = 1, getn(G.METRICS) do
    if G.METRICS[i].key == key then return G.METRICS[i] end
  end
  return nil
end

G.RANGES = { { 60, "1m" }, { 300, "5m" }, { 900, "15m" }, { 1800, "30m" }, { 3600, "1h" }, { 0, "All" } }

-- Visible span: [t0, t1] in session seconds for a range button and the current
-- end of the recording. range = 0 means everything.
function G.window(duration, range)
  if not range or range <= 0 or duration <= range then return 0, math.max(duration, 1) end
  return duration - range, duration
end

-- Columns for a window. Returns a part table (see Series) with `n` columns.
function G.build(series, t0, t1, cols)
  return series:range(t0, t1, cols)
end

-- min, max, average over measured values (-1 means not measured) of a column.
function G.stats(part, col)
  local a = part[col]
  local mn, mx, sum, n = nil, nil, 0, 0
  for i = 1, part.n do
    local v = a[i]
    if v >= 0 then
      if not mn or v < mn then mn = v end
      if not mx or v > mx then mx = v end
      sum = sum + v
      n = n + 1
    end
  end
  if n == 0 then return nil end
  return mn, mx, sum / n
end

-- Height fraction 0..1 of a value in [lo, hi]. A flat series still draws.
function G.fraction(v, lo, hi)
  if hi <= lo then return v > 0 and 0.5 or 0 end
  local f = (v - lo) / (hi - lo)
  if f < 0 then return 0 end
  if f > 1 then return 1 end
  return f
end

-- Scale for a panel: bars start at zero for counts and memory-like values, and
-- at zero for fps and times too, so heights stay honest.
function G.scale(part, m)
  local mn, mx, avg = G.stats(part, m.col)
  if not mn then return nil end
  local top = mx
  if m.tick then
    local tmn, tmx = G.stats(part, m.tick)
    if tmx and tmx > top then top = tmx end
  end
  if top <= 0 then top = 1 end
  -- headroom so the highest bar does not touch the panel edge
  return { lo = 0, hi = top * 1.08, min = mn, max = mx, avg = avg }
end

-- The column under an x offset (0 at the left edge) of a graph `width` pixels
-- wide drawn with `n` columns; nil outside.
function G.columnAt(x, width, n)
  if x < 0 or x >= width or n <= 0 then return nil end
  local c = math.floor(x / width * n) + 1
  if c > n then c = n end
  return c
end

-- The column of a folded part whose time span holds session time t; the last
-- column when t is at or past the end; nil when the part is empty or t is before it.
function G.columnOfTime(part, t)
  if part.n == 0 or t < part.t[1] then return nil end
  for i = 1, part.n do
    if t >= part.t[i] and t < part.t[i] + part.w[i] then return i end
  end
  return part.n
end

-- map column -> incident index for incidents inside the part; where several
-- share a column the most severe (then longest) wins
function G.incidentColumns(incidents, part)
  local map = {}
  for i = 1, getn(incidents) do
    local inc = incidents[i]
    local c = G.columnOfTime(part, inc.t)
    if c and inc.t < part.t[part.n] + part.w[part.n] then
      local cur = map[c]
      if not cur or incidents[cur].sev < inc.sev or (incidents[cur].sev == inc.sev and incidents[cur].peak < inc.peak) then
        map[c] = i
      end
    end
  end
  return map
end

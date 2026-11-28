-- EqDebug: bounded time series.
--
-- One row per sampled second ("fine"). When the fine part passes its cap the
-- oldest rows are folded into coarse buckets of several seconds, and when the
-- coarse part passes its cap its oldest half is merged pairwise. Folding keeps
-- the worst value of each bucket (lowest fps, longest frame, highest latency,
-- highest CPU), so a short severe spike is never averaged away.
--
-- Columns are plain arrays, not one table per sample: a push allocates
-- nothing, and SavedVariables stays small. -1 means "not measured".

local E = EqDebug
local U = E.Util
local Series = {}
Series.__index = Series
E.Series = Series

-- name, how a bucket combines its rows
local COLS = {
  { "t",     "first" },  -- session seconds at the start of the bucket
  { "w",     "sum" },    -- seconds the row covers
  { "fps",   "avg" },    -- mean frames per second (time weighted)
  { "fmin",  "min" },    -- lowest fps of the second (from the longest frame)
  { "ftmax", "max" },    -- longest frame in ms
  { "lat",   "maxn" },   -- latency ms, -1 when not measured
  { "mem",   "last" },   -- Lua memory KB at the end of the bucket
  { "memmax","max" },    -- highest Lua memory KB inside the bucket
  { "cpu",   "maxn" },   -- Lua CPU ms per second, -1 when not measured
  { "alloc", "maxn" },   -- allocation KB per second, -1 when not measured
  { "gc",    "sum" },    -- garbage collections
  { "err",   "sum" },    -- Lua errors
  { "cmb",   "max" },    -- 1 when any second was in combat
  { "inc",   "sum" },    -- incidents that started inside the bucket
}
Series.COLS = COLS
local NC = table.getn(COLS)

local function NewPart()
  local p = { n = 0 }
  for i = 1, NC do p[COLS[i][1]] = {} end
  return p
end

function Series.new(opts)
  opts = opts or {}
  local s = setmetatable({}, Series)
  s.fineCap = opts.fineCap or 7200      -- 2 hours at 1 Hz
  s.chunk = opts.chunk or 600           -- fold this many fine rows at once
  s.bucket = opts.bucket or 10          -- fine rows per coarse bucket
  s.coarseCap = opts.coarseCap or 4320  -- 12 hours of 10 s buckets
  s.fine = NewPart()
  s.coarse = NewPart()
  s.folded = 0                          -- rows ever folded, for the report
  return s
end

function Series:clear()
  self.fine = NewPart()
  self.coarse = NewPart()
  self.folded = 0
end

local function PartSet(p, i, t, w, fps, fmin, ftmax, lat, mem, memmax, cpu, alloc, gc, err, cmb, inc)
  p.t[i], p.w[i], p.fps[i], p.fmin[i], p.ftmax[i] = t, w, fps, fmin, ftmax
  p.lat[i], p.mem[i], p.memmax[i], p.cpu[i], p.alloc[i] = lat, mem, memmax, cpu, alloc
  p.gc[i], p.err[i], p.cmb[i], p.inc[i] = gc, err, cmb, inc
end

local function MaxN(a, b)
  if a < 0 then return b end
  if b < 0 then return a end
  if b > a then return b end
  return a
end

-- fold rows from..to of part `src` into one row appended to `dst`
local function Fold(src, from, to, dst)
  local t, w = src.t[from], 0
  local fpsw, fmin, ftmax, lat, memmax, cpu, alloc, gc, err, cmb, inc = 0, 1e9, 0, -1, 0, -1, -1, 0, 0, 0, 0
  for i = from, to do
    local rw = src.w[i]
    w = w + rw
    fpsw = fpsw + src.fps[i] * rw
    if src.fmin[i] < fmin then fmin = src.fmin[i] end
    if src.ftmax[i] > ftmax then ftmax = src.ftmax[i] end
    lat = MaxN(lat, src.lat[i])
    if src.memmax[i] > memmax then memmax = src.memmax[i] end
    cpu = MaxN(cpu, src.cpu[i])
    alloc = MaxN(alloc, src.alloc[i])
    gc = gc + src.gc[i]
    err = err + src.err[i]
    if src.cmb[i] > cmb then cmb = src.cmb[i] end
    inc = inc + src.inc[i]
  end
  local n = dst.n + 1
  dst.n = n
  if w == 0 then w = 1 end
  PartSet(dst, n, t, w, fpsw / w, fmin, ftmax, lat, src.mem[to], memmax, cpu, alloc, gc, err, cmb, inc)
end

local function Shift(p, k)
  -- drop the first k rows
  local n = p.n
  for c = 1, NC do
    local a = p[COLS[c][1]]
    for i = 1, n - k do a[i] = a[i + k] end
    for i = n - k + 1, n do a[i] = nil end
  end
  p.n = n - k
end

function Series:_foldFine()
  local k = self.chunk
  local fine, coarse = self.fine, self.coarse
  local i = 1
  while i <= k do
    local j = i + self.bucket - 1
    if j > k then j = k end
    Fold(fine, i, j, coarse)
    i = j + 1
  end
  Shift(fine, k)
  self.folded = self.folded + k
  -- coarse over its cap: merge the oldest half pairwise
  if coarse.n > self.coarseCap then
    local half = math.floor(coarse.n / 2)
    local merged = NewPart()
    local i2 = 1
    while i2 <= half do
      local j2 = i2 + 1
      if j2 > half then j2 = half end
      Fold(coarse, i2, j2, merged)
      i2 = j2 + 1
    end
    -- append the untouched newer rows
    for r = half + 1, coarse.n do
      local n = merged.n + 1
      merged.n = n
      for c = 1, NC do
        local name = COLS[c][1]
        merged[name][n] = coarse[name][r]
      end
    end
    self.coarse = merged
  end
end

-- all arguments are numbers; -1 for "not measured"
function Series:push(t, fps, fmin, ftmax, lat, mem, cpu, alloc, gc, err, cmb, inc)
  local p = self.fine
  local n = p.n + 1
  p.n = n
  PartSet(p, n, t, 1, fps, fmin, ftmax, lat, mem, mem, cpu, alloc, gc, err, cmb, inc)
  if n >= self.fineCap + self.chunk then self:_foldFine() end
end

function Series:count()
  return self.coarse.n + self.fine.n
end

-- read row i (1 = oldest) into `out`
function Series:row(i, out)
  local p, k = self.coarse, i
  if i > self.coarse.n then
    p = self.fine
    k = i - self.coarse.n
  end
  if k < 1 or k > p.n then return nil end
  for c = 1, NC do
    local name = COLS[c][1]
    out[name] = p[name][k]
  end
  return out
end

-- Rows between two session times, reduced to at most `maxRows` rows with the
-- same folding rule (worst value wins). Returns a new part table with n rows.
function Series:range(t0, t1, maxRows)
  local src = NewPart()
  local total = self:count()
  local tmp = {}
  for i = 1, total do
    self:row(i, tmp)
    if tmp.t + tmp.w >= t0 and tmp.t <= t1 then
      local n = src.n + 1
      src.n = n
      for c = 1, NC do
        local name = COLS[c][1]
        src[name][n] = tmp[name]
      end
    end
  end
  if not maxRows or src.n <= maxRows then return src end
  local per = math.ceil(src.n / maxRows)
  local dst = NewPart()
  local i = 1
  while i <= src.n do
    local j = i + per - 1
    if j > src.n then j = src.n end
    Fold(src, i, j, dst)
    i = j + 1
  end
  return dst
end

-- Plain table for SavedVariables.
function Series:export()
  local out = { fineCap = self.fineCap, bucket = self.bucket, folded = self.folded, cols = {}, n = self:count() }
  local total = self:count()
  for c = 1, NC do out.cols[COLS[c][1]] = {} end
  local tmp = {}
  for i = 1, total do
    self:row(i, tmp)
    for c = 1, NC do
      local name = COLS[c][1]
      out.cols[name][i] = U.round(tmp[name], 3)
    end
  end
  return out
end

-- Rebuild from export(); every row lands in the coarse part, because a
-- loaded session is history, not a live recording.
function Series.import(data)
  local s = Series.new({ bucket = data.bucket })
  local n = data.n or 0
  if not data.cols then return s end
  for i = 1, n do
    local m = s.coarse.n + 1
    s.coarse.n = m
    for c = 1, NC do
      local name = COLS[c][1]
      local col = data.cols[name]
      s.coarse[name][m] = (col and col[i]) or -1
    end
  end
  s.folded = data.folded or 0
  return s
end

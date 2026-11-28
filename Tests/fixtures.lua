-- Synthetic fixtures. Each builds a Session through the real data structures, so
-- the analysis under test is the production code, not a copy of it.

local H = dofile("Tests/harness.lua")
local Fx = { H = H }

function Fx.load()
  local E = H.pure(H.PURE)
  Fx.E = E
  return E
end

-- an empty session in the given mode with `seconds` of steady fps/latency rows
function Fx.session(opts)
  local E = Fx.load()
  opts = opts or {}
  local s = E.Session.new(nil, 1700000000, opts.mode or "profile")
  local secs = opts.seconds or 600
  local fps = opts.fps or 60
  for t = 1, secs do
    local f = type(fps) == "function" and fps(t) or fps
    local lat = opts.lat and (type(opts.lat) == "function" and opts.lat(t) or opts.lat) or 40
    local mem = opts.mem and opts.mem(t) or 20000
    s.series:push(t, f, f, 1000 / f, lat, mem, opts.cpuTotal or -1, opts.alloc or -1, 0, 0, 0, 0)
    s.totals.frames = s.totals.frames + math.floor(f)
    s.totals.frameMs = s.totals.frameMs + 1000
  end
  s.totals.frameMsMax = 1000 / (type(fps) == "number" and fps or 60)
  s.totals.seconds = secs
  s.meta.duration = secs
  s.meta.mode = opts.mode or "profile"
  s.coverage.seconds[s.meta.mode] = secs
  if s.meta.mode ~= "monitor" then s.coverage.cpu = true; s.coverage.perAddonMemory = true end
  s.coverage.network = true
  s.overhead = { ms = secs * 0.3, frames = secs * 60, secondMs = 0, ui = 0 }
  s.latest = { mem = 20000 }
  return s
end

-- per-second CPU for an addon: fn(t) -> ms per second
function Fx.cpu(s, name, fn, seconds, source)
  local a = s.addons[name] or Fx.E.Session.addon(s, name, name)
  for t = 1, seconds or s.meta.duration do
    local v = fn(t)
    a.ring:push(v)
    a.cpuTotal = a.cpuTotal + v
    if v > a.cpuPeak then a.cpuPeak = v end
  end
  a.cpuSource = source or "script"
  return a
end

-- retained points: fn(i) -> KB, at `n` collections spread over `span` seconds
function Fx.retained(rec, n, span, fn, start)
  start = start or 150
  for i = 1, n do
    Fx.E.Session.pushRetained(rec, start + (i - 1) * span / n, fn(i), 240)
  end
end

-- feed steady frames and spikes through the detector, with attribution
function Fx.frames(s, seconds, fps, spikes, attribute)
  local d = s.spikes
  local now = 0
  local dt = 1000 / fps
  local frames = math.floor(seconds * fps)
  local nextSpike = 1
  local spikeAt = {}
  for _, sp in ipairs(spikes or {}) do spikeAt[math.floor(sp.t * fps)] = sp end
  for i = 1, frames do
    local sp = spikeAt[i]
    local ms = sp and sp.ms or dt
    now = now + ms / 1000
    local ev = d:frame(ms, now)
    if ev == "start" and attribute then
      d.current.culprits = sp and sp.culprits
      d.current.attribution = sp and sp.attribution or "tick"
      d.current.combat = sp and sp.combat or false
      d.current.mode = s.meta.mode
    end
  end
  d:flush()
  return d
end

return Fx

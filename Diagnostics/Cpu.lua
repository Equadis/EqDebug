-- EqDebug: CPU analysis. Pure functions.
--
-- What is measured is Lua script CPU time reported by the client's profiler
-- (GetAddOnCPUUsage and friends, or C_AddOnProfiler). It is not total system
-- CPU, not render time and not network time. A frame budget share is the
-- addon's Lua time per frame divided by the frame time: an estimate of how much
-- of one frame that addon uses, not a promise of how many fps removing it gives.

local E = EqDebug
local U = E.Util
local Cpu = {}
E.CpuAnalysis = Cpu

function Cpu.defaults()
  return {
    amberShare = 1.0,        -- % of the frame budget
    redShare = 3.0,
    minSeconds = 10,         -- seconds of samples before a verdict
    spikyRatio = 5,          -- p99 / median above this = infrequent and costly
    spikyMinMs = 20,         -- ms in one second to matter at all
    onUpdateMsShare = 50,    -- % of an addon's CPU from OnUpdate = OnUpdate heavy
    eventShare = 50,
    lowFps = 30,
    luaShareLow = 25,        -- Lua is under this % of the frame: client side
  }
end

-- "game", "library", "self" or "addon"
function Cpu.kindOf(name)
  if not name then return "addon" end
  if name == "EqDebug" then return "self" end
  if string.find(name, "^Blizzard_") or name == "FrameXML" then return "game" end
  if string.find(name, "^!") or string.find(name, "^Lib") or string.find(name, "^Ace") or
     string.find(name, "Lib$") or string.find(name, "^CallbackHandler") or string.find(name, "^LibStub") then
    return "library"
  end
  return "addon"
end

-- rec.secs: array of Lua ms per second, rec.n samples, rec.sum total ms
-- ctx: { fps, frameMs, seconds, luaTotalAvg }
function Cpu.analyze(rec, ctx, cfg)
  cfg = cfg or Cpu.defaults()
  local n = rec.n or 0
  local out = { samples = n }
  if n == 0 then return out end
  local avg = rec.sum / n
  local med = U.median(rec.secs, n)
  out.avgMsPerSec = avg
  out.medianMsPerSec = med
  out.p95 = U.percentile(rec.secs, 0.95, n)
  out.p99 = U.percentile(rec.secs, 0.99, n)
  out.peakMsPerSec = rec.peak or out.p99
  out.totalMs = rec.total or rec.sum

  if ctx.fps and ctx.fps > 0 then
    out.msPerFrame = avg / ctx.fps
    out.callsPerSec = rec.calls and rec.calls / math.max(ctx.seconds or n, 1) or nil
    if out.callsPerSec and out.callsPerSec > 0 then
      out.msPerCall = avg / out.callsPerSec
    end
    local budget = ctx.frameMs or (1000 / ctx.fps)
    out.budgetShare = out.msPerFrame / budget * 100
  end
  if ctx.luaTotalAvg and ctx.luaTotalAvg > 0 then
    out.luaShare = avg / ctx.luaTotalAvg * 100
  end

  -- trend: first third against last third
  if n >= 9 then
    local k = math.floor(n / 3)
    local a, b = 0, 0
    for i = 1, k do a = a + rec.secs[i] end
    for i = n - k + 1, n do b = b + rec.secs[i] end
    a, b = a / k, b / k
    if a < 0.01 then a = 0.01 end
    out.trend = (b - a) / a          -- +0.5 = 50% more than at the start
  end

  -- shape
  local shape = "sustained"
  if med and med > 0 and out.p99 and out.p99 >= med * cfg.spikyRatio and out.p99 >= cfg.spikyMinMs then
    shape = "infrequent"
  elseif avg < 0.01 then
    shape = "idle"
  end
  out.shape = shape

  -- where the time goes
  if rec.updateMs and rec.eventMs and avg > 0 then
    local total = rec.updateMs + rec.eventMs
    if total > 0 then
      if rec.updateMs / total * 100 >= cfg.onUpdateMsShare then out.source = "onupdate" else out.source = "event" end
    end
  end

  -- severity 0 green, 1 amber, 2 red
  local sev = 0
  if out.budgetShare then
    if out.budgetShare >= cfg.redShare then sev = 2 elseif out.budgetShare >= cfg.amberShare then sev = 1 end
  else
    if avg >= 30 then sev = 2 elseif avg >= 10 then sev = 1 end
  end
  if shape == "infrequent" and sev == 0 then sev = 1 end
  if n < cfg.minSeconds then sev = 0 end
  out.severity = sev
  out.kind = Cpu.kindOf(rec.name)
  return out
end

-- Is the frame cost explained by Lua at all? Returns nil when it cannot tell.
function Cpu.luaFrameShare(luaMsPerSec, fps, frameMs)
  if not luaMsPerSec or not fps or fps <= 0 then return nil end
  local perFrame = luaMsPerSec / fps
  local budget = frameMs or (1000 / fps)
  return perFrame / budget * 100
end

-- Inclusive -> exclusive. nodes: { { id=, parent=, incl= }, ... }. Each node's
-- inclusive time already contains its children, so summing inclusive times
-- counts a child once per ancestor. The exclusive time is what the node spent
-- itself; the exclusive times add up to the roots' inclusive time.
function Cpu.exclusive(nodes)
  local byId = {}
  for i = 1, table.getn(nodes) do byId[nodes[i].id] = nodes[i] end
  local childSum = {}
  for i = 1, table.getn(nodes) do
    local nd = nodes[i]
    if nd.parent and byId[nd.parent] then
      childSum[nd.parent] = (childSum[nd.parent] or 0) + nd.incl
    end
  end
  local out, total = {}, 0
  for i = 1, table.getn(nodes) do
    local nd = nodes[i]
    local ex = nd.incl - (childSum[nd.id] or 0)
    if ex < 0 then ex = 0 end       -- measurement noise can invert a pair
    out[nd.id] = ex
    total = total + ex
  end
  return out, total
end

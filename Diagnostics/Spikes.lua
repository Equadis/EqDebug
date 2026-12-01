-- EqDebug: frame-time spike detector.
--
-- Fed one frame duration at a time, in milliseconds. It works from actual frame
-- time, never from average fps, and keeps a rolling baseline so a session that
-- is simply slow is not reported as a string of spikes.
--
-- A frame is affected when it passes BOTH tests of a level: an absolute limit
-- and a multiple of the rolling baseline. The exception is a freeze (> 250 ms
-- by default), which is always reported.
--
-- Consecutive affected frames, with at most `gapMs` of normal frames between
-- them, are one incident. Pure logic: no game calls, so the suite drives it.

local E = EqDebug
local Spikes = {}
E.Spikes = Spikes

Spikes.SEVERITY = { "moderate", "high", "severe", "freeze" }

function Spikes.defaults()
  return {
    moderate = 33.3, high = 50, severe = 100, freeze = 250,   -- ms
    multModerate = 2.0, multHigh = 1.75, multSevere = 1.5,    -- times baseline
    gapMs = 250,         -- normal frames this long end an incident
    window = 30,         -- frames kept before and after an incident
    maxIncidents = 500,
    warmupFrames = 30,   -- frames used to seed the baseline
  }
end

local Detector = {}
Detector.__index = Detector

function Spikes.new(cfg)
  local d = setmetatable({}, Detector)
  d.cfg = cfg or Spikes.defaults()
  d.list = {}
  d.dropped = 0
  d:reset()
  return d
end

function Detector:reset()
  self.baseline = nil
  self.frames = 0
  self.seed = 0
  self.pre = {}
  self.preHead = 0
  self.current = nil
  self.pending = nil     -- closed incident still collecting "after" frames
  self.pendingN = 0
  self.pendingSum = 0
  self.quiet = 0
  self.clock = 0         -- session ms, advanced by frame()
  self.lowFpsSession = false
  local w = self.cfg.window
  for i = 1, w do self.pre[i] = 0 end
end

function Detector:clearIncidents()
  self.list = {}
  self.dropped = 0
  self.current, self.pending = nil, nil
end

-- 0 = normal, 1..4 = moderate .. freeze
function Spikes.classify(dt, baseline, cfg)
  if dt >= cfg.freeze then return 4 end
  if not baseline then return 0 end
  if dt >= cfg.severe and dt >= baseline * cfg.multSevere then return 3 end
  if dt >= cfg.high and dt >= baseline * cfg.multHigh then return 2 end
  if dt >= cfg.moderate and dt >= baseline * cfg.multModerate then return 1 end
  return 0
end

local function MeanFps(sum, n)
  if n == 0 or sum <= 0 then return nil end
  return 1000 / (sum / n)
end

function Detector:_preFps()
  local w = self.cfg.window
  local n = math.min(self.frames, w)
  if n == 0 then return nil end
  local sum = 0
  for i = 1, w do sum = sum + self.pre[i] end
  -- unused slots hold 0, so divide by the filled count
  return MeanFps(sum, n)
end

local function FinishPending(self)
  local p = self.pending
  if p then
    p.fpsAfter = MeanFps(self.pendingSum, self.pendingN)
    self.pending = nil
  end
end

function Detector:_store(inc)
  local list = self.list
  local cap = self.cfg.maxIncidents
  local n = table.getn(list)
  if n < cap then
    table.insert(list, inc)
    return inc
  end
  -- full: the least important incident makes room, but only for a more
  -- important one. Importance is severity, then peak frame time.
  local worst, wi = nil, nil
  for i = 1, n do
    local x = list[i]
    if not worst or x.sev < worst.sev or (x.sev == worst.sev and x.peak < worst.peak) then
      worst, wi = x, i
    end
  end
  if inc.sev > worst.sev or (inc.sev == worst.sev and inc.peak > worst.peak) then
    table.remove(list, wi)
    table.insert(list, inc)
    self.dropped = self.dropped + 1
    return inc
  end
  self.dropped = self.dropped + 1
  return nil
end

-- dt in ms; now = session seconds. Returns "start", "close" or nil. The
-- incident being built is Detector.current.
function Detector:frame(dt, now)
  local cfg = self.cfg
  self.clock = self.clock + dt
  self.frames = self.frames + 1

  -- seed the baseline from the first frames, ignoring the loading hitch
  if not self.baseline then
    self.seed = self.seed + 1
    if self.seed == 1 then self.seedSum = 0 end
    if dt < cfg.freeze then self.seedSum = self.seedSum + dt else self.seedSum = self.seedSum + cfg.moderate end
    if self.seed >= cfg.warmupFrames then
      self.baseline = self.seedSum / self.seed
    end
  end

  local level = Spikes.classify(dt, self.baseline, cfg)
  local event = nil

  if level > 0 then
    local cur = self.current
    if not cur then
      FinishPending(self)
      cur = {
        t = now, ms = 0, frames = 0, peak = 0, sev = 0,
        baseline = self.baseline and (1000 / self.baseline) or nil,
        fpsBefore = self:_preFps(),
        fpsAfter = nil,
        preMs = nil,
      }
      -- frames before the incident, oldest first
      cur.preMs = self:recentFrames({})
      self.current = cur
      event = "start"
      self.quiet = 0
      self.spanMs = 0
    end
    cur.frames = cur.frames + 1
    self.spanMs = self.spanMs + dt + self.quiet
    cur.ms = self.spanMs
    self.quiet = 0
    if dt > cur.peak then cur.peak = dt end
    if level > cur.sev then cur.sev = level end
    cur.last = now
  elseif self.current then
    self.quiet = self.quiet + dt
    if self.quiet >= cfg.gapMs then
      -- close: the incident ends with its last affected frame
      local cur = self.current
      self.current = nil
      local stored = self:_store(cur)
      if stored then
        self.pending = stored
        self.pendingN = 0
        self.pendingSum = 0
      end
      event = "close"
      self.closed = cur
      self.quiet = 0
    end
  end

  -- frames after a closed incident feed its "fps after"
  if self.pending and not (level > 0) and event ~= "close" then
    self.pendingN = self.pendingN + 1
    self.pendingSum = self.pendingSum + dt
    if self.pendingN >= cfg.window then FinishPending(self) end
  end

  -- baseline: slow moving, and an affected frame counts as at most 1.5x so a
  -- spike cannot drag the baseline up and hide the next one
  if self.baseline then
    local x = dt
    local cap = self.baseline * 1.5
    if x > cap then x = cap end
    self.baseline = self.baseline + (x - self.baseline) * 0.02
  end

  -- frame history for the "before" window
  local w = cfg.window
  local h = self.preHead + 1
  if h > w then h = 1 end
  self.preHead = h
  self.pre[h] = dt
  -- keep `pre` oldest first for the copy above
  return event
end

-- Close an open incident (stop of a recording). Returns it or nil.
function Detector:flush()
  local cur = self.current
  if cur then
    self.current = nil
    local s = self:_store(cur)
    self.closed = cur
    FinishPending(self)
    return s
  end
  FinishPending(self)
  return nil
end

function Detector:baselineFps()
  if not self.baseline then return nil end
  return 1000 / self.baseline
end

-- order the stored frame history oldest first (ring -> array)
function Detector:recentFrames(out)
  local w = self.cfg.window
  for i = 1, w do
    local idx = self.preHead + i
    if idx > w then idx = idx - w end
    out[i] = self.pre[idx]
  end
  return out
end

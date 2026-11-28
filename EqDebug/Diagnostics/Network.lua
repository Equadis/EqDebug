-- EqDebug: network and latency analysis.
--
-- What the client exposes is GetNetStats(): incoming and outgoing bandwidth and
-- the home latency. The latency value is refreshed by the client only now and
-- then, so a latency sample is stored only when the value CHANGES, together with
-- the age of the reading. Reading the same value again is not a new measurement
-- and never becomes a sample.
--
-- EqDebug cannot see packet loss, routing, Wi-Fi, the ISP or the server. Findings
-- say "observed", "likely contributor" or "inconclusive" and never name those.

local E = EqDebug
local U = E.Util
local Net = {}
E.NetAnalysis = Net

function Net.defaults()
  return {
    latAmber = 150, latRed = 300,       -- ms
    jitterRatio = 0.5,                  -- sd / median above this = unstable
    spikeAbs = 80, spikeMult = 2,       -- a sample above max(median*2, median+80)
    minSamples = 3,
    commsAmber = 120, commsRed = 600,   -- addon messages per minute
    coincideWindow = 5,                 -- seconds
    maxSamples = 600,
  }
end

local State = {}
State.__index = State

function Net.new(cfg)
  local s = setmetatable({}, State)
  s.cfg = cfg or Net.defaults()
  s:reset()
  return s
end

function State:reset()
  self.t = {}            -- session seconds of each stored sample
  self.v = {}            -- latency ms
  self.n = 0
  self.lastValue = nil
  self.lastChange = nil  -- session seconds the value last changed
  self.reads = 0
  self.bwInMax, self.bwOutMax = 0, 0
  self.bwInSum, self.bwOutSum, self.bwN = 0, 0, 0
  self.comms = {}        -- [addon] = { msgs, bytes }
  self.commMsgs, self.commBytes = 0, 0
end

-- one call per second. Returns true when a NEW latency sample was stored.
function State:read(now, latency, bwIn, bwOut)
  self.reads = self.reads + 1
  if bwIn and bwOut then
    if bwIn > self.bwInMax then self.bwInMax = bwIn end
    if bwOut > self.bwOutMax then self.bwOutMax = bwOut end
    self.bwInSum = self.bwInSum + bwIn
    self.bwOutSum = self.bwOutSum + bwOut
    self.bwN = self.bwN + 1
  end
  -- the client reports 0 until it has measured once; that is "not measured"
  if latency == nil or latency <= 0 then return false end
  if latency == self.lastValue and self.n > 0 then return false end
  self.lastValue = latency
  self.lastChange = now
  local cap = self.cfg.maxSamples
  if self.n >= cap then
    for i = 1, cap - 1 do
      self.t[i], self.v[i] = self.t[i + 1], self.v[i + 1]
    end
    self.n = cap - 1
  end
  self.n = self.n + 1
  self.t[self.n], self.v[self.n] = now, latency
  return true
end

-- seconds since the value last changed; nil when never measured
function State:age(now)
  if not self.lastChange then return nil end
  return now - self.lastChange
end

function State:count(addon, bytes)
  local c = self.comms[addon]
  if not c then
    c = { msgs = 0, bytes = 0 }
    self.comms[addon] = c
  end
  c.msgs = c.msgs + 1
  c.bytes = c.bytes + bytes
  self.commMsgs = self.commMsgs + 1
  self.commBytes = self.commBytes + bytes
end

function State:summary()
  local n = self.n
  local s = { samples = n, reads = self.reads }
  if n == 0 then return s end
  local st = U.stats(self.v, n)
  s.current = self.v[n]
  s.min, s.max, s.avg, s.sd = st.min, st.max, st.avg, st.sd
  s.median = U.median(self.v, n)
  local j, jn = 0, 0
  for i = 2, n do
    j = j + math.abs(self.v[i] - self.v[i - 1])
    jn = jn + 1
  end
  s.jitter = jn > 0 and (j / jn) or 0
  s.variation = s.median > 0 and (s.sd / s.median) or 0
  s.spikes = Net.spikes(self.v, self.t, n, self.cfg, s.median)
  if self.bwN > 0 then
    s.bwInAvg, s.bwOutAvg = self.bwInSum / self.bwN, self.bwOutSum / self.bwN
    s.bwInMax, s.bwOutMax = self.bwInMax, self.bwOutMax
  end
  return s
end

-- samples well above the median: list of { t, v }
function Net.spikes(v, t, n, cfg, median)
  local out = {}
  if n < cfg.minSamples then return out end
  median = median or U.median(v, n)
  local limit = math.max(median * cfg.spikeMult, median + cfg.spikeAbs)
  for i = 1, n do
    if v[i] > limit then out[table.getn(out) + 1] = { t = t[i], v = v[i] } end
  end
  return out
end

local function Finding(id, conf, sev, text, ev)
  return { id = id, confidence = conf, severity = sev, text = text, evidence = ev or {} }
end

-- ns: State:summary(); fs: { fpsAvg, lowFps, spikes, highSpikes, seconds };
-- incidents: array of { t = seconds }; sess: seconds recorded.
-- Returns an array of findings; each has a confidence of
-- "measured" (an observation), "likely" (a contributor) or "inconclusive".
function Net.classify(ns, fs, incidents, commsPerMin, cfg)
  cfg = cfg or Net.defaults()
  local out = {}
  local lowFrames = fs.lowFps or (fs.highSpikes or 0) > 0

  if not ns or ns.samples < cfg.minSamples then
    out[1] = Finding("net.insufficient", "inconclusive", 0,
      "Not enough latency readings to judge the connection.",
      { "The client refreshes latency rarely; keep recording for a few minutes.",
        "Readings stored: " .. (ns and ns.samples or 0) })
    -- comms can still be judged
  else
    local ev = {
      "median " .. U.ms(ns.median) .. ", min " .. U.ms(ns.min) .. ", max " .. U.ms(ns.max),
      "variation " .. string.format("%.2f", ns.variation) .. " (sd / median)",
      ns.samples .. " readings",
    }
    if ns.median >= cfg.latRed then
      out[table.getn(out) + 1] = Finding("net.latency.high", "measured", 2, "High latency: median " .. U.ms(ns.median) .. ".", ev)
    elseif ns.median >= cfg.latAmber then
      out[table.getn(out) + 1] = Finding("net.latency.high", "measured", 1, "Elevated latency: median " .. U.ms(ns.median) .. ".", ev)
    end
    if ns.variation > cfg.jitterRatio and ns.samples >= 5 then
      out[table.getn(out) + 1] = Finding("net.latency.unstable", "measured", 1, "Latency is unstable (readings vary by more than half of the median).", ev)
    end
    local nsp = table.getn(ns.spikes or {})
    if nsp > 0 then
      out[table.getn(out) + 1] = Finding("net.latency.spikes", "measured", nsp >= 3 and 1 or 0,
        nsp .. " latency spike(s) above " .. U.ms(math.max(ns.median * cfg.spikeMult, ns.median + cfg.spikeAbs)) .. ".", ev)
    end

    local latGood = ns.median < cfg.latAmber and ns.variation <= cfg.jitterRatio
    if latGood and lowFrames then
      out[table.getn(out) + 1] = Finding("net.local", "likely", 0,
        "Latency is stable while frames are slow: the loss is local to this machine, not the connection.", ev)
    elseif (not latGood) and not lowFrames then
      out[table.getn(out) + 1] = Finding("net.remote", "inconclusive", 1,
        "Latency is high while frame times are stable. The delay is in the connection or the server; EqDebug cannot tell which.", ev)
    end

    -- co-occurrence of latency spikes with frame-time incidents
    local co = 0
    local sp = ns.spikes or {}
    for i = 1, table.getn(sp) do
      for j = 1, table.getn(incidents or {}) do
        if math.abs(sp[i].t - incidents[j].t) <= cfg.coincideWindow then
          co = co + 1
          break
        end
      end
    end
    if co >= 2 then
      out[table.getn(out) + 1] = Finding("net.coincide", "likely", 1,
        co .. " latency spikes happened within " .. cfg.coincideWindow .. " s of a frame-time incident. This is a correlation, not proof of cause.", ev)
    end
  end

  if commsPerMin and commsPerMin >= cfg.commsAmber then
    out[table.getn(out) + 1] = Finding("net.comms", "measured", commsPerMin >= cfg.commsRed and 2 or 1,
      string.format("Addons sent %.0f messages per minute.", commsPerMin),
      { "Counts only; message contents are never stored." })
  end
  return out
end

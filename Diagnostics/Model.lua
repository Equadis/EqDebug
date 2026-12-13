-- EqDebug: the diagnostic model.
--
-- Model.Analyze(session) turns a session into one list of rows. The results
-- table, the troubleshooter, the widget tooltip, the history view and the ZIP
-- report all read these rows; there is no second analysis anywhere.
--
-- A row:
--   id, source, issue, category, severity (0 green, 1 amber, 2 red),
--   confidence ("measured" | "likely" | "inconclusive"),
--   score (0..100, for ranking), impact (number) + impactText, trend,
--   evidence (array of strings), action (string), scope, combat, incidents
--
-- Confidence: "measured" = the numbers are direct readings. "likely" = a
-- contributor supported by measurement but not proven. "inconclusive" = a
-- pattern worth knowing about with too little evidence. Correlation is never
-- written as cause.

local E = EqDebug
local U = E.Util
local Model = {}
E.Model = Model

local getn = table.getn

Model.CATEGORIES = {
  { "all", "All" }, { "spikes", "FPS Spikes" }, { "fpsloss", "FPS Loss" },
  { "network", "Network" }, { "leaks", "Memory Leaks" }, { "memory", "Memory Usage" },
  { "gc", "Garbage Collection" }, { "errors", "Errors" }, { "events", "Events" },
  { "frames", "Frames" }, { "functions", "Functions" }, { "unknown", "Unknown" },
}
Model.SEVERITY_NAMES = { [0] = "Info", [1] = "Warning", [2] = "Critical" }

function Model.defaultConfig()
  return {
    cpu = E.CpuAnalysis.defaults(),
    mem = E.MemoryAnalysis.defaults(),
    net = E.NetAnalysis.defaults(),
    minCpuMsPerSec = 0.5,       -- addons below this are not listed at all
    eventSpamPerSec = 50, eventSpamRed = 200,
    funcCallsPerSec = 500, funcMsPerSec = 2,
    overheadAmber = 1.0, overheadRed = 3.0,   -- % of the frame budget
    maxSpikeRows = 60,
    conflictMinIncidents = 3, conflictRatio = 0.7,
  }
end

-- [[ row plumbing ]]

local function NewModel()
  return { rows = {}, byId = {}, notes = {}, limits = {}, summary = {} }
end

local function Add(m, r)
  r.evidence = r.evidence or {}
  r.severity = r.severity or 0
  r.confidence = r.confidence or "measured"
  r.score = U.clamp(r.score or 0, 0, 100)
  r.scope = r.scope or "addon"
  r.incidents = r.incidents or {}
  m.rows[getn(m.rows) + 1] = r
  m.byId[r.id] = r
  return r
end

local function SevFromScore(score)
  if score >= 66 then return 2 end
  if score >= 33 then return 1 end
  return 0
end

-- [[ summary of the whole recording ]]

local function Summarise(s, m)
  local sum = m.summary
  local n = s.series:count()
  sum.seconds = s.meta.duration or 0
  sum.mode = s.meta.mode
  local fpsList, w = {}, 0
  local wsum, fmin = 0, nil
  local row = {}
  for i = 1, n do
    s.series:row(i, row)
    fpsList[i] = row.fps
    wsum = wsum + row.fps * row.w
    w = w + row.w
    if row.fmin > 0 and (not fmin or row.fmin < fmin) then fmin = row.fmin end
  end
  if w > 0 then
    sum.fpsAvg = wsum / w
    sum.fpsMedian = U.median(fpsList, n)
    sum.fpsMin = fmin
    sum.fps1Low = U.percentile(fpsList, 0.01, n)
  end
  local t = s.totals
  if t.frames > 0 then
    sum.frameMsAvg = t.frameMs / t.frames
    sum.frameMsMax = t.frameMsMax
    sum.frames = t.frames
  end
  if t.luaCpuSeconds > 0 then sum.luaCpuAvg = t.luaCpuMs / t.luaCpuSeconds end
  sum.memKB = s.latest and s.latest.mem
  sum.incidents = getn(s.spikes.list)
  sum.incidentsDropped = s.spikes.dropped
  sum.gcCount = s.gcTotal
  sum.errors = s.errors.total
  sum.combatSeconds = t.combatSeconds
  sum.baselineFps = s.spikes:baselineFps()
  local counts = { 0, 0, 0, 0 }
  for i = 1, getn(s.spikes.list) do
    local sv = s.spikes.list[i].sev
    counts[sv] = counts[sv] + 1
  end
  sum.bySeverity = counts
end

-- [[ coverage and limits ]]

local function Coverage(s, m)
  local cov, L = s.coverage, m.limits
  local sec = cov.seconds
  m.coverage = {
    mode = s.meta.mode, seconds = sec, cpu = cov.cpu, addonProfiler = cov.addonProfiler,
    perAddonMemory = cov.perAddonMemory, deep = cov.deep, network = cov.network,
  }
  local total = sec.monitor + sec.profile + sec.deep
  if total < 60 then
    L[getn(L) + 1] = "The recording is shorter than a minute; most analysis needs several minutes."
  end
  if sec.profile + sec.deep == 0 then
    L[getn(L) + 1] = cov.perAddonMemory
      and "Monitor mode only: per-addon CPU was not collected, so CPU contributors cannot be named. Memory was."
      or "Monitor mode only: per-addon CPU and memory were not collected, so contributors cannot be named."
  end
  if not cov.cpu and not cov.addonProfiler then
    L[getn(L) + 1] = "No CPU timing was available (needs ClassicAPI and scriptProfile=1, or C_AddOnProfiler)."
  elseif cov.addonProfiler and not cov.cpu then
    L[getn(L) + 1] = "CPU values come from C_AddOnProfiler per-tick averages, not from script timers."
  end
  if not cov.perAddonMemory then
    L[getn(L) + 1] = "Per-addon memory was not available; leak analysis uses total Lua memory only."
  end
  if sec.deep == 0 then
    L[getn(L) + 1] = "Deep Scan did not run: frame, event and function attribution is not available."
  end
  if not cov.network then
    L[getn(L) + 1] = "GetNetStats was not available: no latency or bandwidth data."
  end
  L[getn(L) + 1] = "CPU figures are Lua script time only, not total system CPU, rendering or network time."
  L[getn(L) + 1] = "Incident attribution before profiling was enabled does not exist and is not inferred."
end

-- [[ FPS spikes ]]

local function CulpritLines(inc)
  local out = {}
  if inc.culprits then
    local label = "measured in that tick"
    if inc.attribution == "second" then label = "highest CPU in the second that held the incident" end
    out[1] = "Contributors (" .. label .. "):"
    for i = 1, getn(inc.culprits) do
      out[i + 1] = "  " .. inc.culprits[i].addon .. "  " .. U.ms(inc.culprits[i].ms)
    end
  else
    out[1] = "No attribution: profiling was not enabled when this happened."
  end
  return out
end

local function SpikeRows(s, m, cfg)
  local list = s.spikes.list
  local n = getn(list)
  local names = { "Moderate", "High", "Severe", "Freeze" }
  local shown = 0
  -- most severe first when there are more than we can list
  local order = {}
  for i = 1, n do order[i] = i end
  table.sort(order, function(a, b)
    local x, y = list[a], list[b]
    if x.sev ~= y.sev then return x.sev > y.sev end
    if x.peak ~= y.peak then return x.peak > y.peak end
    return a < b
  end)

  local involved = {}     -- addon -> { count, ms, ticks }
  for oi = 1, n do
    local i = order[oi]
    local inc = list[i]
    local top = inc.culprits and inc.culprits[1]
    if inc.culprits then
      for q = 1, getn(inc.culprits) do
        local c = inc.culprits[q]
        local rec = involved[c.addon]
        if not rec then rec = { count = 0, ms = 0, exact = 0, ids = {} }; involved[c.addon] = rec end
        rec.count = rec.count + 1
        rec.ms = rec.ms + c.ms
        if inc.attribution == "tick" then rec.exact = rec.exact + 1 end
        if getn(rec.ids) < 20 then rec.ids[getn(rec.ids) + 1] = i end
      end
    end
    if shown < cfg.maxSpikeRows then
      shown = shown + 1
      local ev = {
        string.format("%s: frame took %s (baseline %s fps)", names[inc.sev], U.ms(inc.peak), U.fps(inc.baseline)),
        string.format("Duration %s over %d frame(s); fps before %s, after %s",
          U.ms(inc.ms), inc.frames, U.fps(inc.fpsBefore), inc.fpsAfter and U.fps(inc.fpsAfter) or "n/a"),
        "Combat: " .. (inc.combat and "yes" or "no"),
      }
      if inc.lat then
        ev[getn(ev) + 1] = "Latency " .. U.ms(inc.lat) .. " (reading " .. U.duration(inc.latAge) .. " old)"
      else
        ev[getn(ev) + 1] = "Latency: n/a"
      end
      if inc.memKB then ev[getn(ev) + 1] = "Lua memory " .. U.kb(inc.memKB) end
      if inc.gcContained then
        ev[getn(ev) + 1] = "A garbage collection ran inside the slow frame (its pause is part of the frame time; the pause alone is not separable)."
      elseif inc.gcNear then
        ev[getn(ev) + 1] = "A garbage collection ran within a second: correlated, not shown to be the cause."
      end
      local cl = CulpritLines(inc)
      for q = 1, getn(cl) do ev[getn(ev) + 1] = cl[q] end
      if inc.events then
        local names2 = {}
        for q = 1, math.min(getn(inc.events), 5) do names2[q] = inc.events[q].name .. " x" .. inc.events[q].count end
        ev[getn(ev) + 1] = "Recent events: " .. table.concat(names2, ", ")
      end

      local conf, src = "measured", "Unattributed"
      if top then
        src = top.addon
        conf = (inc.attribution == "tick") and "measured" or "likely"
      else
        conf = "inconclusive"
      end
      local sev = (inc.sev >= 3) and 2 or 1
      Add(m, {
        id = "spike:" .. i, category = "spikes", source = src, scope = E.CpuAnalysis.kindOf(src == "Unattributed" and "x" or src),
        issue = string.format("%s spike %s at %s", names[inc.sev], U.ms(inc.peak), U.clock(inc.t)),
        severity = sev, confidence = conf, score = math.min(100, inc.peak / 4 + inc.sev * 10),
        impact = inc.peak, impactText = U.ms(inc.peak), evidence = ev, combat = inc.combat,
        incidents = { i }, t = inc.t,
        action = top and ("Record again in Profile mode and watch whether " .. top.addon .. " repeats. Disabling it for a test run is a controlled way to check.")
                       or "Switch to Profile mode and record again to attribute the next spike.",
      })
    end
  end
  if n > shown then
    m.notes[getn(m.notes) + 1] = string.format("%d incidents; the %d most severe are listed.", n, shown)
  end

  -- contributors across incidents
  for name, rec in pairs(involved) do
    if rec.count >= 2 then
      local share = rec.count / n * 100
      local conf = (rec.exact >= rec.count / 2) and "measured" or "likely"
      Add(m, {
        id = "spiker:" .. name, category = "spikes", source = name, scope = E.CpuAnalysis.kindOf(name),
        issue = string.format("Among the top CPU users in %d of %d spikes", rec.count, n),
        severity = (rec.count >= 3 and share >= 50 and rec.ms / rec.count >= 10) and 2
          or ((share >= 25 and rec.ms / rec.count >= 5) and 1 or 0),
        confidence = conf,
        score = math.min(100, share * 0.6 + math.min(40, rec.ms / rec.count / 2)), impact = rec.count, impactText = rec.count .. " spikes",
        evidence = {
          string.format("Present in %.0f%% of recorded incidents", share),
          string.format("Average CPU when present: %s", U.ms(rec.ms / rec.count)),
          rec.exact .. " of those readings were per-tick measurements; the rest cover a whole second.",
          "Being busy during a spike does not prove it caused the spike.",
        },
        incidents = rec.ids,
        action = "Compare two recordings, one with " .. name .. " disabled, to test whether the spikes go away.",
      })
      local a = s.addons[name]
      if a then a.spikes = rec.count end
    end
  end
  return involved
end

-- [[ sustained CPU ]]

local function CpuRows(s, m, cfg)
  local sum = m.summary
  local ctx = { fps = sum.fpsAvg, frameMs = sum.frameMsAvg, seconds = sum.seconds, luaTotalAvg = 0 }
  -- the Lua total is the sum of the addons' own averages
  local recs = {}
  for i = 1, getn(s.addonOrder) do
    local a = s.addons[s.addonOrder[i]]
    if a.ring.n > 0 then
      local arr = a.ring:toArray()
      local total = 0
      for q = 1, a.ring.n do total = total + arr[q] end
      recs[getn(recs) + 1] = { a = a, rec = { name = a.name, secs = arr, n = a.ring.n, sum = total, peak = a.cpuPeak,
                                               total = a.cpuTotal, updateMs = a.updateMs, eventMs = a.eventMs } }
      if a.name ~= "EqDebug" then ctx.luaTotalAvg = ctx.luaTotalAvg + total / a.ring.n end
    end
  end
  local out = {}
  for i = 1, getn(recs) do
    local a, rec = recs[i].a, recs[i].rec
    local r = E.CpuAnalysis.analyze(rec, ctx, cfg.cpu)
    if r.avgMsPerSec and r.avgMsPerSec >= cfg.minCpuMsPerSec and a.name ~= "EqDebug" then
      local ev = {
        string.format("Average %s per second (median %s, p95 %s, p99 %s, peak %s)", U.ms(r.avgMsPerSec), U.ms(r.medianMsPerSec),
          U.ms(r.p95), U.ms(r.p99), U.ms(r.peakMsPerSec)),
        "Total measured: " .. U.ms(r.totalMs) .. " over " .. U.duration(r.samples) .. " (one-second samples)",
      }
      if r.msPerFrame then ev[getn(ev) + 1] = string.format("About %s per frame, %s of the frame time", U.ms(r.msPerFrame), U.pct(r.budgetShare)) end
      if r.luaShare then ev[getn(ev) + 1] = string.format("%s of the measured Lua CPU of all addons", U.pct(r.luaShare)) end
      if r.trend then
        local word = r.trend > 0.25 and "rising" or (r.trend < -0.25 and "falling" or "steady")
        ev[getn(ev) + 1] = string.format("Trend %s (%+.0f%% from the first to the last third)", word, r.trend * 100)
      end
      if a.cpuSource == "profiler" then ev[getn(ev) + 1] = "Source: C_AddOnProfiler per-tick average (an estimate)." end
      local issue = "Sustained Lua CPU use"
      local action = "Check this addon's settings for update-rate or scan options. A controlled test (disable it, record again, compare) shows the real gain."
      if r.shape == "infrequent" then
        issue = "Infrequent expensive operations"
        action = "The cost arrives in bursts. Look for a periodic scan or rebuild in its settings."
      elseif r.source == "onupdate" then
        issue = "Heavy OnUpdate execution"
        action = "OnUpdate handlers run every frame. See the Frames list in Deep Scan."
      elseif r.source == "event" then
        issue = "Heavy event processing"
      end
      if r.kind == "library" then issue = "Shared library overhead"; action = "Libraries are shared; find which addon drives their use in Deep Scan." end
      if r.kind == "game" then issue = "Blizzard UI overhead"; action = "This is game code. It is usually reduced by changing UI settings, not by removing an addon." end
      ev[getn(ev) + 1] = "A measure of Lua time, not total system CPU; removing it does not guarantee a matching fps gain."
      local score = (r.budgetShare or (r.avgMsPerSec / 3)) * 12
      local cb
      if a.cN and a.oN and a.cN > 3 and a.oN > 3 then
        local ca, oa = a.cSum / a.cN, a.oSum / a.oN
        if ca > oa * 1.5 then cb = true elseif oa > ca * 1.5 then cb = false end
        ev[getn(ev) + 1] = string.format("In combat %s per second, out of combat %s", U.ms(ca), U.ms(oa))
      end
      Add(m, {
        id = "cpu:" .. a.name, category = "fpsloss", source = a.name, scope = r.kind, issue = issue,
        severity = r.severity, confidence = (a.cpuSource == "script") and "measured" or "likely",
        score = score, impact = r.avgMsPerSec, impactText = U.ms(r.avgMsPerSec) .. "/s",
        trend = r.trend, evidence = ev, action = action, combat = cb, data = r,
      })
      out[getn(out) + 1] = r
    end
  end
  return ctx
end

-- [[ memory, leaks and collections ]]

local function MemoryRows(s, m, cfg)
  local mc = cfg.mem
  local function MakeLeak(name, title, xs, ys, n, scope)
    local r = E.MemoryAnalysis.classify(xs, ys, n, mc)
    if r.class == "leak" then
      local conf = r.confidence
      local sev = (conf == "likely") and 2 or 1
      if r.slopeKBMin and r.slopeKBMin < mc.minSlope * 3 and conf == "likely" then sev = 1 end
      Add(m, {
        id = "leak:" .. name, category = "leaks", source = title, scope = scope,
        issue = (conf == "likely") and "Suspected memory leak" or "Possible memory growth (not enough evidence)",
        severity = sev, confidence = conf, score = math.min(100, (r.slopeKBMin or 0) / 2),
        impact = r.slopeKBMin, impactText = U.kb(r.slopeKBMin) .. "/min", trend = r.slopeKBMin and r.slopeKBMin / 1000,
        evidence = r.evidence, data = r,
        action = "Reload the UI and record again to see whether the growth returns. Report it to the addon author with the figures above.",
      })
    elseif r.class == "cache" then
      Add(m, {
        id = "cache:" .. name, category = "memory", source = title, scope = scope,
        issue = "Cache growth (slowing)", severity = 0, confidence = "likely",
        score = 10, impact = r.growthKB, impactText = "+" .. U.kb(r.growthKB), evidence = r.evidence, data = r,
        action = "No action needed unless memory keeps rising.",
      })
    elseif r.class == "init" then
      Add(m, {
        id = "init:" .. name, category = "memory", source = title, scope = scope,
        issue = "Normal start-up allocation", severity = 0, confidence = "likely", score = 2,
        impact = r.growthKB, impactText = "+" .. U.kb(r.growthKB), evidence = r.evidence, data = r,
        action = "None.",
      })
    end
    return r
  end

  -- whole Lua state
  local tot = s.total
  MakeLeak("lua-total", "Lua total (all addons)", tot.retX, tot.retY, tot.retN, "addon")

  for i = 1, getn(s.addonOrder) do
    local a = s.addons[s.addonOrder[i]]
    if a.name ~= "EqDebug" then
      if a.retN >= 2 then MakeLeak(a.name, a.title or a.name, a.retX, a.retY, a.retN, a.kind) end
      if a.mem then
        local sev = 0
        local issue = "Memory use"
        local ev = { "Current " .. U.kb(a.mem) .. ", highest " .. U.kb(a.memMax) }
        if a.memFirst then ev[2] = "First reading " .. U.kb(a.memFirst) .. ", now " .. U.kb(a.mem) end
        if a.mem >= mc.highMemoryKB then
          issue = "High memory use"
          sev = 1
          ev[getn(ev) + 1] = "High memory is not a leak by itself; see Memory Leaks for growth."
        end
        if a.mem >= 1024 then
          Add(m, {
            id = "mem:" .. a.name, category = "memory", source = a.title or a.name, scope = a.kind,
            issue = issue, severity = sev, confidence = "measured", score = math.min(100, a.mem / 1024),
            impact = a.mem, impactText = U.kb(a.mem), evidence = ev, data = { memKB = a.mem },
            action = sev > 0 and "Check the addon's data or cache settings." or "None.",
          })
        end
      end
      -- churn
      if a.allocSecs > 10 then
        local rate = a.allocKB / a.allocSecs
        local lvl = E.MemoryAnalysis.churnLevel(rate, mc)
        if lvl >= 2 then
          local ret = a.retN >= 4 and E.MemoryAnalysis.classify(a.retX, a.retY, a.retN, mc) or nil
          local stable = ret and (ret.class == "stable")
          Add(m, {
            id = "churn:" .. a.name, category = "gc", source = a.title or a.name, scope = a.kind,
            issue = stable and "Memory churn (temporary allocation, retained memory stable)" or "High allocation rate",
            severity = lvl == 3 and 2 or 1, confidence = "likely", score = math.min(100, rate / 20),
            impact = rate, impactText = U.kbRate(rate),
            evidence = {
              string.format("Allocated about %s over %s of observation (windows with a collection are skipped, so this is a lower bound)",
                U.kbRate(rate), U.duration(a.allocSecs)),
              string.format("Peak %s", U.kbRate(a.allocPeak)),
              stable and "Retained memory after collections is flat, so this memory is freed again: it costs collector work, not growth." or
                "Not enough collections yet to say whether the memory is retained.",
            },
            action = "Temporary tables and string concatenation in frequently called code create this. Ask the author to reuse tables or cache strings.",
          })
        end
      end
    end
  end

  -- collections overall
  local g = E.MemoryAnalysis.gcSummary(s.gcs, s.meta.duration, mc)
  m.gc = g
  if g.count > 0 then
    local ev = {
      string.format("%d collections (%.1f per minute), %s freed on average", g.count, g.perMin, U.kb(g.avgFreedKB)),
    }
    if g.allocRateKBs then ev[getn(ev) + 1] = "Allocation rate between collections " .. U.kbRate(g.allocRateKBs) end
    if g.spikeCorrelated > 0 then
      ev[getn(ev) + 1] = g.spikeCorrelated .. " collection(s) coincided with a frame-time spike (correlated; a pause alone cannot be isolated)."
    end
    if g.containedExcessMs and g.containedExcessMs > 5 then
      ev[getn(ev) + 1] = "The frame containing a collection ran " .. U.ms(g.containedExcessMs) .. " over baseline at the median."
    end
    if g.manual > 0 then ev[getn(ev) + 1] = g.manual .. " collection(s) were started manually and are marked on the timeline." end
    local sev = 0
    local issue = "Garbage collection"
    if g.frequent then sev = 1; issue = "Frequent garbage collection" end
    if g.allocRateKBs and g.allocRateKBs >= mc.churnHigh then sev = 2; issue = "Heavy allocation churn" end
    Add(m, {
      id = "gc:total", category = "gc", source = "Lua (all addons)", scope = "addon", issue = issue,
      severity = sev, confidence = "measured", score = math.min(100, (g.allocRateKBs or 0) / 20),
      impact = g.perMin, impactText = string.format("%.1f/min", g.perMin), evidence = ev,
      action = sev > 0 and "Find the allocation sources in Profile or Deep Scan mode." or "None.",
    })
  end
end

-- [[ network ]]

local function NetworkRows(s, m, cfg)
  local ns = s.net:summary()
  m.net = ns
  local sum = m.summary
  local lowFps = sum.fpsAvg and sum.fpsAvg < cfg.cpu.lowFps
  local fs = { fpsAvg = sum.fpsAvg, lowFps = lowFps, spikes = sum.incidents,
               highSpikes = (sum.bySeverity[2] or 0) + (sum.bySeverity[3] or 0) + (sum.bySeverity[4] or 0),
               seconds = sum.seconds }
  local perMin = nil
  if sum.seconds > 30 and s.net.commMsgs > 0 then perMin = s.net.commMsgs / (sum.seconds / 60) end
  local incs = {}
  for i = 1, getn(s.spikes.list) do incs[i] = { t = s.spikes.list[i].t } end
  local list = E.NetAnalysis.classify(ns, fs, incs, perMin, cfg.net)
  for i = 1, getn(list) do
    local f = list[i]
    local ev = f.evidence
    local src = "Connection"
    if f.id == "net.comms" then src = "Addon messages" end
    Add(m, {
      id = f.id, category = "network", source = src, scope = "unknown", issue = f.text, severity = f.severity,
      confidence = f.confidence, score = f.severity * 40 + 5,
      impact = ns and ns.median, impactText = ns and ns.median and U.ms(ns.median) or "n/a", evidence = ev,
      action = (f.id == "net.comms") and "See the per-addon message counts under the offending addon." or
        (f.id == "net.local" and "Look at the FPS Loss and Memory results instead." or "Nothing in-game can fix the connection; a wired link or a different time of day are the usual checks."),
    })
  end
  if perMin then
    -- per-addon counts, sorted
    local arr = {}
    for who, c in pairs(s.net.comms) do arr[getn(arr) + 1] = { who = who, c = c } end
    table.sort(arr, function(a, b) return a.c.msgs > b.c.msgs end)
    for i = 1, math.min(getn(arr), 5) do
      local c = arr[i].c
      local rate = c.msgs / (sum.seconds / 60)
      if rate >= 20 then
        Add(m, {
          id = "comm:" .. arr[i].who, category = "network", source = arr[i].who, scope = "addon",
          issue = string.format("Sends %.0f addon messages per minute", rate), severity = rate >= cfg.net.commsRed and 2 or (rate >= cfg.net.commsAmber and 1 or 0),
          confidence = "measured", score = math.min(100, rate / 6), impact = rate, impactText = string.format("%.0f/min", rate),
          evidence = { c.msgs .. " messages, about " .. U.kb(c.bytes / 1024) .. " of payload (message contents are never stored)" },
          action = "Check the addon's sync or broadcast options.",
        })
      end
    end
  end
end

-- [[ errors ]]

local function ErrorRows(s, m, cfg)
  local list = s.errors.list
  local spam = s.errors:spammers()
  local isSpam = {}
  for i = 1, getn(spam) do isSpam[spam[i]] = true end
  for i = 1, math.min(getn(list), 30) do
    local e = list[i]
    local sp = isSpam[e]
    local ev = {
      "Occurred " .. e.count .. " times between " .. U.clock(e.first) .. " and " .. U.clock(e.last),
      e.msg,
    }
    if e.stack then ev[getn(ev) + 1] = "Stack: " .. e.stack end
    if getn(e.incidents) > 0 then ev[getn(ev) + 1] = "Seen during incident(s): " .. table.concat(e.incidents, ", ") end
    if sp then ev[getn(ev) + 1] = string.format("About %.0f per minute: error spam costs frame time itself.", e.perMin or 0) end
    Add(m, {
      id = "error:" .. i, category = "errors", source = e.addon or "Unknown", scope = e.addon and E.CpuAnalysis.kindOf(e.addon) or "unknown",
      issue = (sp and "Error spam: " or "Lua error: ") .. U.sanitize(e.msg, 90),
      severity = sp and 2 or (e.count >= 5 and 1 or 0), confidence = "measured", score = math.min(100, e.count),
      impact = e.count, impactText = e.count .. "x", evidence = ev, incidents = e.incidents,
      action = e.addon and ("Update or report " .. e.addon .. " with this message.") or "Report the message to the addon author.",
    })
  end
  if s.errors.overflow > 0 then
    m.notes[getn(m.notes) + 1] = s.errors.overflow .. " occurrences of further distinct errors were not stored (cap reached)."
  end
end

-- [[ deep: frames, events, functions ]]

local function DeepRows(s, m, cfg)
  local sum = m.summary
  local fps = sum.fpsAvg
  -- frames
  local arr = {}
  for key, rec in pairs(s.frames) do arr[getn(arr) + 1] = rec end
  table.sort(arr, function(a, b) return a.cpuRate > b.cpuRate end)
  for i = 1, math.min(getn(arr), 25) do
    local f = arr[i]
    if f.cpuRate >= 0.2 or f.alloc > 2048 then
      local ev = {
        string.format("%s per second over %s calls per second", U.ms(f.cpuRate), string.format("%.0f", f.callRate)),
        "Total " .. U.ms(f.cpu) .. " in " .. f.calls .. " calls; allocated " .. U.kb(f.alloc),
        "Owner: " .. (f.owner or "FrameXML"),
      }
      local perCall = f.callRate > 0 and (f.cpuRate / f.callRate) or nil
      if perCall then ev[getn(ev) + 1] = "Average " .. U.ms(perCall) .. " per call" end
      local topEv = nil
      for en, fe in pairs(f.events) do
        if not topEv or fe.cpu > topEv.cpu then topEv = { name = en, cpu = fe.cpu, count = fe.count } end
      end
      if topEv then ev[getn(ev) + 1] = "Most expensive event: " .. topEv.name .. " (" .. U.ms(topEv.cpu) .. " in " .. topEv.count .. ")" end
      local perFrame = fps and fps > 0 and (f.cpuRate / fps) or nil
      local share = perFrame and sum.frameMsAvg and (perFrame / sum.frameMsAvg * 100) or nil
      Add(m, {
        id = "frame:" .. f.name .. "|" .. (f.owner or "FrameXML"), category = "frames", source = f.owner or "FrameXML",
        scope = E.CpuAnalysis.kindOf(f.owner or "Blizzard_"), issue = "Frame " .. f.name,
        severity = (share and share >= 3) and 2 or ((share and share >= 1) and 1 or 0), confidence = "measured",
        score = (share or f.cpuRate) * 12, impact = f.cpuRate, impactText = U.ms(f.cpuRate) .. "/s", evidence = ev,
        action = "Frames with an OnUpdate run every frame. Ask the owner to throttle it.",
      })
    end
  end
  -- events
  local evs = {}
  for name, ev in pairs(s.events) do evs[getn(evs) + 1] = ev end
  table.sort(evs, function(a, b) return a.fireRate > b.fireRate end)
  for i = 1, math.min(getn(evs), 15) do
    local ev = evs[i]
    if ev.fireRate >= 10 then
      local sev = ev.fireRate >= cfg.eventSpamRed and 2 or (ev.fireRate >= cfg.eventSpamPerSec and 1 or 0)
      local lines = {
        string.format("Fires %.0f times per second (%d total), %d registered frames", ev.fireRate, ev.fires, ev.listeners or 0),
      }
      if E.Compat.caps.cpuTimes or E.Compat.caps.scriptProfile then
        lines[getn(lines) + 1] = "Handlers: " .. U.ms(ev.cpu) .. " total, " .. U.ms(ev.cpuRate) .. " per second"
      end
      if ev.alloc > 0 then lines[getn(lines) + 1] = "Handlers allocated " .. U.kb(ev.alloc) end
      Add(m, {
        id = "event:" .. ev.name, category = "events", source = "Game events", scope = "game",
        issue = (sev > 0 and "Event spam: " or "Event: ") .. ev.name,
        severity = sev, confidence = "measured", score = math.min(100, ev.fireRate / 4 + ev.cpuRate * 5),
        impact = ev.fireRate, impactText = string.format("%.0f/s", ev.fireRate), evidence = lines,
        action = sev > 0 and "Many addons listening to a busy event multiplies the cost. Check which addons register for it." or "None.",
      })
    end
  end
  -- functions
  local fl = {}
  for name, f in pairs(s.funcs) do fl[getn(fl) + 1] = f end
  table.sort(fl, function(a, b) return a.cpuRate > b.cpuRate end)
  for i = 1, math.min(getn(fl), 20) do
    local f = fl[i]
    if f.cpuRate >= 0.3 or f.callRate >= cfg.funcCallsPerSec then
      local repeated = f.callRate >= cfg.funcCallsPerSec and f.cpuRate >= cfg.funcMsPerSec
      Add(m, {
        id = "func:" .. f.name, category = "functions", source = f.owner or "FrameXML",
        scope = E.CpuAnalysis.kindOf(f.owner or "Blizzard_"),
        issue = (repeated and "Repeated expensive call: " or "Function: ") .. f.name,
        severity = repeated and 1 or 0, confidence = "measured", score = f.cpuRate * 8,
        impact = f.cpuRate, impactText = U.ms(f.cpuRate) .. "/s",
        evidence = {
          string.format("%s per second, %.0f calls per second", U.ms(f.cpuRate), f.callRate),
          "Exclusive total " .. U.ms(f.cpu) .. ", inclusive total " .. U.ms(f.incl) .. " in " .. f.calls .. " calls",
          f.callRate > 0 and ("Average " .. U.ms(f.cpuRate / f.callRate) .. " per call") or "",
        },
        action = repeated and "Caching the result of this call would remove most of the cost." or "None.",
      })
    end
  end
end

-- [[ client-side, overhead and interactions ]]

local function OtherRows(s, m, cfg, ctx, involved)
  local sum = m.summary
  -- low fps that Lua does not explain
  if sum.fpsAvg and sum.fpsAvg < cfg.cpu.lowFps and ctx.luaTotalAvg and ctx.luaTotalAvg >= 0 and
     (s.coverage.cpu or s.coverage.addonProfiler) then
    local share = E.CpuAnalysis.luaFrameShare(ctx.luaTotalAvg, sum.fpsAvg, sum.frameMsAvg)
    if share and share < cfg.cpu.luaShareLow then
      Add(m, {
        id = "unattributed:fps", category = "unknown", source = "Client", scope = "unknown",
        issue = "Low fps that addon scripts do not explain",
        severity = 1, confidence = "likely", score = 55, impact = 100 - share, impactText = U.pct(100 - share) .. " outside Lua",
        evidence = {
          string.format("Average %s fps (%s per frame)", U.fps(sum.fpsAvg), U.ms(sum.frameMsAvg)),
          string.format("Measured Lua script time is only %s of each frame", U.pct(share)),
          "The remaining time is rendering, the game engine or the system, which EqDebug cannot see.",
        },
        action = "Lower graphics settings, view distance and shadow quality, and close other programs. Addons are unlikely to be the main cause.",
      })
    end
  end
  -- spikes without attribution
  local un = 0
  for i = 1, getn(s.spikes.list) do
    if not s.spikes.list[i].culprits then un = un + 1 end
  end
  if un > 0 and getn(s.spikes.list) > 0 and un >= getn(s.spikes.list) / 2 and s.meta.mode == "monitor" then
    Add(m, {
      id = "unattributed:spikes", category = "unknown", source = "Unattributed", scope = "unknown",
      issue = un .. " spike(s) have no attribution", severity = 0, confidence = "inconclusive", score = 20,
      impact = un, impactText = un .. " incidents",
      evidence = { "Monitor mode records that a spike happened but not which addon was running." },
      action = "Record in Profile mode to attribute future spikes.",
    })
  end
  -- EqDebug's own overhead
  local o = s.overhead
  if o.frames > 0 and sum.seconds > 0 then
    local msPerSec = o.ms / sum.seconds
    local perFrame = o.ms / o.frames
    local share = sum.frameMsAvg and (perFrame / sum.frameMsAvg * 100) or nil
    local sev = 0
    if share and share >= cfg.overheadRed then sev = 2 elseif share and share >= cfg.overheadAmber then sev = 1 end
    local a = s.addons["EqDebug"]
    local ev = {
      string.format("Frame handler %s per frame (%s per second), measured with the client's high resolution timer", U.ms(perFrame), U.ms(msPerSec)),
      "Mode: " .. s.meta.mode,
    }
    if share then ev[getn(ev) + 1] = string.format("About %s of the frame time", U.pct(share)) end
    if a and a.ring.n > 0 then
      local arr = a.ring:toArray()
      local t = 0
      for i = 1, a.ring.n do t = t + arr[i] end
      ev[getn(ev) + 1] = "Once-a-second sampling and analysis: " .. U.ms(t / a.ring.n) .. " per second (script profiler)"
    end
    if a and a.mem then ev[getn(ev) + 1] = "Memory " .. U.kb(a.mem) end
    if o.ui > 0 then ev[getn(ev) + 1] = "Interface drawing: " .. U.ms(o.ui / math.max(sum.seconds, 1)) .. " per second while open" end
    Add(m, {
      id = "overhead:self", category = "fpsloss", source = "EqDebug", scope = "self",
      issue = "EqDebug profiling overhead", severity = sev, confidence = "measured", score = (share or 0) * 10,
      impact = msPerSec, impactText = U.ms(msPerSec) .. "/s", evidence = ev,
      action = sev > 0 and "Switch to a lighter mode, or close the window, to reduce EqDebug's own cost." or "None.",
    })
  elseif o.frames == 0 and not E.Compat.caps.timer then
    m.limits[getn(m.limits) + 1] = "EqDebug's own overhead could not be measured: no high resolution timer."
  end
  -- possible interactions between two addons
  local ids = {}
  local pairsSeen = {}
  local n = getn(s.spikes.list)
  if n >= cfg.conflictMinIncidents then
    local members = {}
    for i = 1, n do
      local inc = s.spikes.list[i]
      if inc.culprits then
        for q = 1, getn(inc.culprits) do
          for r = q + 1, getn(inc.culprits) do
            local a, b = inc.culprits[q].addon, inc.culprits[r].addon
            if a > b then a, b = b, a end
            local k = a .. "\1" .. b
            pairsSeen[k] = (pairsSeen[k] or 0) + 1
          end
        end
      end
    end
    for k, c in pairs(pairsSeen) do
      if c >= cfg.conflictMinIncidents and c / n >= cfg.conflictRatio * 0.5 then
        local a, b = nil, nil
        local sep = string.find(k, "\1", 1, true)
        a, b = string.sub(k, 1, sep - 1), string.sub(k, sep + 1)
        Add(m, {
          id = "pair:" .. a .. "+" .. b, category = "spikes", source = a .. " + " .. b, scope = "addon",
          issue = "Often busy together during spikes",
          severity = 1, confidence = "inconclusive", score = c / n * 60, impact = c, impactText = c .. " of " .. n,
          evidence = {
            a .. " and " .. b .. " were both among the top CPU users in " .. c .. " of " .. n .. " incidents.",
            "That can mean they interact, share a library, or simply both react to the same game event. It does not show a conflict.",
          },
          action = "Test it: record once as is, record once with " .. a .. " disabled, then compare the two sessions in History. EqDebug never disables addons itself.",
        })
      end
    end
  end
end

-- [[ entry points ]]

function Model.rank(a, b)
  if a.severity ~= b.severity then return a.severity > b.severity end
  if a.score ~= b.score then return a.score > b.score end
  return a.id < b.id
end

function Model.Analyze(s, cfg)
  cfg = cfg or Model.defaultConfig()
  local m = NewModel()
  Summarise(s, m)
  Coverage(s, m)
  local involved = SpikeRows(s, m, cfg)
  local ctx = CpuRows(s, m, cfg)
  MemoryRows(s, m, cfg)
  NetworkRows(s, m, cfg)
  ErrorRows(s, m, cfg)
  DeepRows(s, m, cfg)
  OtherRows(s, m, cfg, ctx, involved)
  table.sort(m.rows, Model.rank)
  m.counts = { green = 0, amber = 0, red = 0 }
  for i = 1, getn(m.rows) do
    local sv = m.rows[i].severity
    if sv == 0 then m.counts.green = m.counts.green + 1
    elseif sv == 1 then m.counts.amber = m.counts.amber + 1
    else m.counts.red = m.counts.red + 1 end
  end
  return m
end

-- The troubleshooter: the rows that need action, best-supported first, plus the
-- headline sentences. No separate logic: a finding is a row.
function Model.Findings(m)
  local out = {}
  for i = 1, getn(m.rows) do
    local r = m.rows[i]
    if r.severity >= 1 and r.category ~= "network" or (r.category == "network" and r.severity >= 1) then
      out[getn(out) + 1] = r
    end
  end
  return out
end

-- Per-addon profile used by the expandable detail view and the report.
function Model.AddonProfile(m, s, name)
  local p = { name = name, rows = {}, incidents = {}, frames = {}, events = {}, functions = {}, recommendations = {} }
  for i = 1, getn(m.rows) do
    local r = m.rows[i]
    if r.source == name then
      p.rows[getn(p.rows) + 1] = r
      if r.action and r.action ~= "None." and r.severity >= 1 then p.recommendations[getn(p.recommendations) + 1] = r.action end
    end
  end
  for i = 1, getn(s.spikes.list) do
    local inc = s.spikes.list[i]
    if inc.culprits then
      for q = 1, getn(inc.culprits) do
        if inc.culprits[q].addon == name then
          p.incidents[getn(p.incidents) + 1] = i
          break
        end
      end
    end
  end
  for _, f in pairs(s.frames) do
    if f.owner == name then p.frames[getn(p.frames) + 1] = f end
  end
  table.sort(p.frames, function(a, b) return a.cpuRate > b.cpuRate end)
  for _, f in pairs(s.funcs) do
    if f.owner == name then p.functions[getn(p.functions) + 1] = f end
  end
  table.sort(p.functions, function(a, b) return a.cpuRate > b.cpuRate end)
  for _, f in pairs(s.frames) do
    if f.owner == name then
      for en, fe in pairs(f.events) do
        p.events[getn(p.events) + 1] = { name = en, cpu = fe.cpu, count = fe.count, alloc = fe.alloc, frame = f.name }
      end
    end
  end
  table.sort(p.events, function(a, b) return a.cpu > b.cpu end)
  local a = s.addons[name]
  if a then
    p.memKB, p.memMax = a.mem, a.memMax
    p.errors = 0
    for i = 1, getn(s.errors.list) do
      if s.errors.list[i].addon == name then p.errors = p.errors + s.errors.list[i].count end
    end
    p.msgs = a.msgs
  end
  return p
end

-- plain-text summary: the same sentences go to the screen and to summary.txt
function Model.SummaryLines(m, s)
  local L = {}
  local function Add2(t) L[getn(L) + 1] = t end
  local sum = m.summary
  Add2("EqDebug " .. E.VERSION .. " diagnostic summary")
  Add2("Recording: " .. U.duration(sum.seconds) .. ", mode " .. (sum.mode or "?") .. ", " .. (sum.frames or 0) .. " frames")
  if sum.fpsAvg then
    Add2(string.format("FPS: average %s, median %s, lowest second %s, 1%% low %s",
      U.fps(sum.fpsAvg), U.fps(sum.fpsMedian), U.fps(sum.fpsMin), U.fps(sum.fps1Low)))
  end
  Add2(string.format("Incidents: %d (moderate %d, high %d, severe %d, freeze %d)", sum.incidents,
    sum.bySeverity[1], sum.bySeverity[2], sum.bySeverity[3], sum.bySeverity[4]))
  local function Section(title, cat, filter)
    Add2("")
    Add2(title)
    local any = false
    for i = 1, getn(m.rows) do
      local r = m.rows[i]
      if r.category == cat and (not filter or filter(r)) and (r.severity >= 1 or cat == "leaks") then
        any = true
        Add2(string.format("  [%s/%s] %s: %s (%s)", Model.SEVERITY_NAMES[r.severity], r.confidence, r.source, r.issue, r.impactText or ""))
      end
    end
    if not any then Add2("  none found") end
  end
  Section("Largest FPS spike contributors", "spikes", function(r) return string.sub(r.id, 1, 7) == "spiker:" end)
  Section("Largest sustained FPS loss contributors", "fpsloss")
  Section("Suspected memory leaks", "leaks")
  Section("Excessive allocation sources", "gc")
  Section("Network-related findings", "network")
  Section("Repeated Lua errors", "errors")
  Add2("")
  Add2("Recommended troubleshooting actions")
  local f = Model.Findings(m)
  local seen = {}
  local k = 0
  for i = 1, getn(f) do
    local a = f[i].action
    if a and a ~= "None." and not seen[a] and k < 8 then
      seen[a] = true
      k = k + 1
      Add2("  " .. k .. ". " .. f[i].source .. ": " .. a)
    end
  end
  if k == 0 then Add2("  No action recommended from this recording.") end
  Add2("")
  Add2("Profiling coverage and limitations")
  for i = 1, getn(m.limits) do Add2("  - " .. m.limits[i]) end
  for i = 1, getn(m.notes) do Add2("  - " .. m.notes[i]) end
  Add2("Confidence: measured = direct readings; likely = supported but not proven; inconclusive = too little evidence. Correlation is not cause.")
  return L
end

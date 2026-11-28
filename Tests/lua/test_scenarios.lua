-- The ten synthetic fixtures from the specification, run through the shared
-- model. Each asserts what the troubleshooter says AND what it must not say.

local Fx = dofile("Tests/fixtures.lua")

local function Analyze(s) return Fx.E.Model.Analyze(s) end
local function Row(m, id) return m.byId[id] end
local function First(m) return Fx.E.Model.Findings(m)[1] end

local function SpikeAt(list, from, every, to, ms, culprits, attribution)
  for t = from, to, every do list[#list + 1] = { t = t, ms = ms, culprits = culprits, attribution = attribution } end
end

return function(t)
  t.case("1. an addon using CPU continuously: sustained FPS loss, measured", function()
    local s = Fx.session({ seconds = 600 })
    Fx.cpu(s, "HeavyAddon", function() return 40 end)
    Fx.cpu(s, "QuietAddon", function() return 0.1 end)
    local m = Analyze(s)
    local r = Row(m, "cpu:HeavyAddon")
    t.ok(r, "no CPU row")
    t.eq(r.category, "fpsloss"); t.eq(r.severity, 2); t.eq(r.confidence, "measured")
    t.eq(r.issue, "Sustained Lua CPU use")
    t.no(Row(m, "cpu:QuietAddon"), "a negligible addon must not be listed")
    t.eq(First(m).id, "cpu:HeavyAddon")
    t.no(m.byId["leak:HeavyAddon"]); t.no(m.byId["spiker:HeavyAddon"])
    -- not described as total system CPU, and the gain is not promised
    local text = table.concat(r.evidence, " ")
    t.ok(text:find("not total system CPU"))
    t.ok(text:find("does not guarantee"))
  end)

  t.case("2. an addon causing a large spike every 30 seconds", function()
    local s = Fx.session({ seconds = 600 })
    local sp = {}
    SpikeAt(sp, 30, 30, 570, 150, { { addon = "PeriodicScan", ms = 90 }, { addon = "Other", ms = 3 } }, "tick")
    Fx.frames(s, 600, 60, sp, true)
    Fx.cpu(s, "PeriodicScan", function(i) return (i - math.floor(i / 30) * 30 == 0) and 90 or 0.3 end)
    local m = Analyze(s)
    t.eq(#s.spikes.list, 19)
    local r = Row(m, "spiker:PeriodicScan")
    t.ok(r, "contributor row missing")
    t.eq(r.severity, 2); t.eq(r.confidence, "measured")
    t.eq(Row(m, "cpu:PeriodicScan").issue, "Infrequent expensive operations")
    t.eq(First(m).category, "spikes")
    t.eq(First(m).source, "PeriodicScan")
  end)

  t.case("3. retained memory growth is a suspected leak with evidence", function()
    local s = Fx.session({ seconds = 1500 })
    local a = Fx.E.Session.addon(s, "Leaky", "Leaky")
    a.mem = 4000
    Fx.retained(a, 20, 1200, function(i) return 1000 + i * 150 end)
    local m = Analyze(s)
    local r = Row(m, "leak:Leaky")
    t.ok(r, "leak row missing")
    t.eq(r.category, "leaks"); t.eq(r.confidence, "likely")
    t.ok(#r.evidence >= 3)
    t.eq(First(m).category, "leaks")
    t.no(r.issue:lower():find("confirmed"))
  end)

  t.case("4. high allocation with stable retained memory is churn, not a leak", function()
    local s = Fx.session({ seconds = 600 })
    local a = Fx.E.Session.addon(s, "Churny", "Churny")
    a.mem = 5000; a.allocKB = 150000; a.allocSecs = 500; a.allocPeak = 900
    Fx.retained(a, 16, 450, function(i) return 5000 + math.fmod(i, 3) end)
    local m = Analyze(s)
    t.ok(Row(m, "churn:Churny"), "churn row missing")
    t.eq(Row(m, "churn:Churny").category, "gc")
    t.no(Row(m, "leak:Churny"), "stable retained memory must not be a leak")
    t.ok(Row(m, "churn:Churny").issue:find("churn"))
  end)

  t.case("5. high latency with stable frame times", function()
    local s = Fx.session({ seconds = 600, fps = 90 })
    for i = 1, 12 do s.net:read(i * 45, 300 + i, 4, 2) end
    local m = Analyze(s)
    t.eq(Row(m, "net.latency.high").severity, 2)
    t.eq(Row(m, "net.latency.high").confidence, "measured")
    t.eq(Row(m, "net.remote").confidence, "inconclusive")
    t.eq(First(m).category, "network")
    t.no(Row(m, "net.local"))
    for _, r in ipairs(m.rows) do
      t.no(r.category == "network" and r.issue:lower():find("packet loss"), "claims data the addon cannot see")
    end
  end)

  t.case("6. low fps with no identifiable addon CPU is a client-side finding", function()
    local s = Fx.session({ seconds = 600, fps = 20 })
    Fx.cpu(s, "Alpha", function() return 0.2 end)
    local m = Analyze(s)
    local r = Row(m, "unattributed:fps")
    t.ok(r, "unattributed finding missing")
    t.eq(r.category, "unknown"); t.eq(r.confidence, "likely")
    t.eq(First(m).id, "unattributed:fps")
    t.no(Row(m, "cpu:Alpha"))
  end)

  t.case("7. an addon generating repeated Lua errors", function()
    local s = Fx.session({ seconds = 600 })
    for i = 1, 600 do s.errors:record("Interface\\AddOns\\Noisy\\n.lua:9: attempt to index nil", nil, i * 0.1, 1700000000 + i) end
    local m = Analyze(s)
    t.eq(#s.errors.list, 1)
    local r = Row(m, "error:1")
    t.ok(r.issue:find("^Error spam"))
    t.eq(r.severity, 2); t.eq(r.source, "Noisy")
    t.eq(First(m).category, "errors")
  end)

  t.case("8. several addons contributing to the same incidents", function()
    local s = Fx.session({ seconds = 600 })
    local sp = {}
    SpikeAt(sp, 20, 40, 540, 130, { { addon = "AddonA", ms = 50 }, { addon = "AddonB", ms = 30 }, { addon = "AddonC", ms = 20 } }, "tick")
    Fx.frames(s, 600, 60, sp, true)
    local m = Analyze(s)
    for _, n in ipairs({ "AddonA", "AddonB", "AddonC" }) do t.ok(Row(m, "spiker:" .. n), n .. " missing") end
    local pair = m.byId["pair:AddonA+AddonB"]
    t.ok(pair, "the pairing was not noticed")
    t.eq(pair.confidence, "inconclusive")
    t.ok(pair.action:find("disabled") and pair.action:find("never disables"), "must recommend a controlled test")
    t.ok(table.concat(pair.evidence, " "):find("does not show a conflict"))
  end)

  t.case("9. missing profiling capabilities: nothing is invented", function()
    local s = Fx.session({ seconds = 600, mode = "monitor" })
    local sp = {}
    SpikeAt(sp, 30, 60, 540, 140, nil, nil)
    Fx.frames(s, 600, 60, sp, false)
    local m = Analyze(s)
    local joined = table.concat(m.limits, " ")
    t.ok(joined:find("Monitor mode only"))
    t.ok(joined:find("No CPU timing"))
    local r = Row(m, "spike:1")
    t.ok(r); t.eq(r.source, "Unattributed"); t.eq(r.confidence, "inconclusive")
    t.ok(Row(m, "unattributed:spikes"))
    for _, row in ipairs(m.rows) do
      t.no(row.category == "fpsloss" and row.id ~= "overhead:self", "CPU row in monitor mode: " .. row.id)
    end
    t.ok(table.concat(r.evidence, " "):find("No attribution"))
  end)

  t.case("10. a long session with thousands of incidents stays bounded", function()
    local s = Fx.session({ seconds = 10800, fps = 60 })
    local d = s.spikes
    local now = 0
    for i = 1, 3000 do
      for f = 1, 40 do now = now + 0.0167; d:frame(16.7, now) end
      now = now + 0.12
      d:frame(i == 1500 and 400 or 120, now)
    end
    d:flush()
    t.eq(#d.list, 500)
    t.eq(d.dropped, 2500)
    local freeze = false
    for _, inc in ipairs(d.list) do if inc.sev == 4 then freeze = true end end
    t.ok(freeze, "the freeze was dropped")
    t.ok(s.series:count() < 7200 + 600 + 4320, "series unbounded: " .. s.series:count())
    t.ok(s.series.folded > 0)
    local t0 = os.clock()
    local m = Analyze(s)
    t.ok(os.clock() - t0 < 3, "analysis too slow")
    t.ok(#m.rows < 400)
    local pack = Fx.E.Store.Pack(s)
    t.ok(Fx.E.Store.Estimate(pack) < 250000, "pack too large: " .. Fx.E.Store.Estimate(pack))
    -- folded rows keep the worst frame time
    local part = s.series:range(0, 1e9, 100)
    local worst = 0
    for i = 1, part.n do if part.ftmax[i] > worst then worst = part.ftmax[i] end end
    t.near(worst, 1000 / 60, 1)
  end)
end

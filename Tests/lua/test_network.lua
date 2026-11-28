local Fx = dofile("Tests/fixtures.lua")
return function(t)
  t.case("an unchanged latency reading is not a new sample", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    t.ok(n:read(1, 40, 1, 1))
    for s = 2, 30 do t.no(n:read(s, 40, 1, 1), "repeat of the same value stored") end
    t.eq(n.n, 1)
    t.eq(n.reads, 30)
    t.ok(n:read(31, 55, 1, 1))
    t.eq(n.n, 2)
  end)

  t.case("the age of the reading grows until the value changes", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    n:read(10, 40, 0, 0)
    t.near(n:age(25), 15, 1e-9)
    n:read(30, 60, 0, 0)
    t.near(n:age(31), 1, 1e-9)
    t.eq(E.NetAnalysis.new():age(5), nil)
  end)

  t.case("latency statistics: median, min, max, jitter, spikes", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    local vals = { 40, 42, 41, 300, 43, 40, 44, 39 }
    for i, v in ipairs(vals) do n:read(i * 30, v, 1, 1) end
    local s = n:summary()
    t.eq(s.samples, 8)
    t.eq(s.min, 39); t.eq(s.max, 300)
    t.near(s.median, 41.5, 0.01)
    t.eq(#s.spikes, 1)
    t.eq(s.spikes[1].v, 300)
    t.ok(s.jitter > 20)
  end)

  t.case("high latency with stable frames is inconclusive about the cause", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    for i = 1, 10 do n:read(i * 30, 320 + i, 1, 1) end
    local list = E.NetAnalysis.classify(n:summary(), { fpsAvg = 90, lowFps = false, highSpikes = 0 }, {}, nil)
    local high = t.has(list, function(f) return f.id == "net.latency.high" end)
    t.eq(high.confidence, "measured")
    t.eq(high.severity, 2)
    local remote = t.has(list, function(f) return f.id == "net.remote" end)
    t.eq(remote.confidence, "inconclusive")
    t.no(remote.text:lower():find("isp") or remote.text:lower():find("wi%-fi") or remote.text:lower():find("packet"))
  end)

  t.case("stable latency with low fps points away from the connection", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    for i = 1, 10 do n:read(i * 30, 38 + (i % 3), 1, 1) end
    local list = E.NetAnalysis.classify(n:summary(), { fpsAvg = 18, lowFps = true, highSpikes = 0 }, {}, nil)
    local f = t.has(list, function(x) return x.id == "net.local" end)
    t.eq(f.confidence, "likely")
  end)

  t.case("latency spikes that coincide with incidents are a correlation, worded as one", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    local vals = { 40, 41, 400, 42, 40, 500, 41, 40 }
    for i, v in ipairs(vals) do n:read(i * 30, v, 1, 1) end
    local list = E.NetAnalysis.classify(n:summary(), { fpsAvg = 60, lowFps = false, highSpikes = 2 },
      { { t = 91 }, { t = 181 } }, nil)
    local f = t.has(list, function(x) return x.id == "net.coincide" end)
    t.eq(f.confidence, "likely")
    t.ok(f.text:find("not proof"))
  end)

  t.case("too little data is reported as insufficient", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    n:read(1, 50, 1, 1)
    local list = E.NetAnalysis.classify(n:summary(), { fpsAvg = 60 }, {}, nil)
    t.eq(list[1].id, "net.insufficient")
    t.eq(list[1].confidence, "inconclusive")
  end)

  t.case("addon message counts keep counts and sizes, never contents", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    n:count("Alpha", 40); n:count("Alpha", 60); n:count("Beta", 10)
    t.eq(n.comms.Alpha.msgs, 2)
    t.eq(n.comms.Alpha.bytes, 100)
    t.eq(n.commMsgs, 3)
    for k, v in pairs(n.comms.Alpha) do t.ok(type(v) == "number") end
    local list = E.NetAnalysis.classify(n:summary(), { fpsAvg = 60 }, {}, 400)
    t.has(list, function(f) return f.id == "net.comms" end)
  end)

  t.case("stored latency samples are bounded", function()
    local E = Fx.load()
    local n = E.NetAnalysis.new()
    for i = 1, 2000 do n:read(i, 40 + i, 0, 0) end
    t.ok(n.n <= 600)
  end)
end

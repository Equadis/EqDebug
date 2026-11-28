local Fx = dofile("Tests/fixtures.lua")
return function(t)
  local function rec(E, values)
    local ring = E.Util.Ring.new(900)
    local sum, peak = 0, 0
    for _, v in ipairs(values) do ring:push(v); sum = sum + v; if v > peak then peak = v end end
    return { name = "Addon", secs = ring:toArray(), n = ring.n, sum = sum, peak = peak, total = sum }
  end

  t.case("sustained CPU is classified with frame budget share", function()
    local E = Fx.load()
    local v = {}
    for i = 1, 120 do v[i] = 40 end
    local r = E.CpuAnalysis.analyze(rec(E, v), { fps = 60, frameMs = 16.7, seconds = 120, luaTotalAvg = 50 })
    t.eq(r.shape, "sustained")
    t.near(r.avgMsPerSec, 40, 0.01)
    t.near(r.msPerFrame, 40 / 60, 0.01)
    t.near(r.budgetShare, 40 / 60 / 16.7 * 100, 0.05)
    t.eq(r.severity, 2)
    t.near(r.luaShare, 80, 0.1)
  end)

  t.case("percentiles are computed from per-second samples", function()
    local E = Fx.load()
    local v = {}
    for i = 1, 100 do v[i] = i end
    local r = E.CpuAnalysis.analyze(rec(E, v), { fps = 60, frameMs = 16.7, seconds = 100 })
    t.near(r.medianMsPerSec, 50.5, 0.01)
    t.near(r.p95, 95.05, 0.1)
    t.near(r.p99, 99.01, 0.1)
  end)

  t.case("rare expensive work is 'infrequent', not sustained", function()
    local E = Fx.load()
    local v = {}
    for i = 1, 120 do v[i] = (math.fmod(i, 30) == 0) and 90 or 0.3 end
    local r = E.CpuAnalysis.analyze(rec(E, v), { fps = 60, frameMs = 16.7, seconds = 120 })
    t.eq(r.shape, "infrequent")
    t.ok(r.severity >= 1)
  end)

  t.case("too few samples gives no verdict", function()
    local E = Fx.load()
    local r = E.CpuAnalysis.analyze(rec(E, { 80, 80, 80 }), { fps = 60, frameMs = 16.7, seconds = 3 })
    t.eq(r.severity, 0)
  end)

  t.case("trend compares the first and last third", function()
    local E = Fx.load()
    local v = {}
    for i = 1, 90 do v[i] = i < 31 and 10 or (i < 61 and 20 or 40) end
    local r = E.CpuAnalysis.analyze(rec(E, v), { fps = 60, frameMs = 16.7, seconds = 90 })
    t.near(r.trend, 3, 0.01)
  end)

  t.case("nested inclusive times are not double counted", function()
    local E = Fx.load()
    local ex, total = E.CpuAnalysis.exclusive({
      { id = "root", incl = 100 }, { id = "child", parent = "root", incl = 60 }, { id = "grand", parent = "child", incl = 25 },
    })
    t.near(ex.root, 40, 1e-9); t.near(ex.child, 35, 1e-9); t.near(ex.grand, 25, 1e-9)
    t.near(total, 100, 1e-9, "exclusive times must add up to the root's inclusive time")
  end)

  t.case("measurement noise cannot produce negative exclusive time", function()
    local E = Fx.load()
    local ex = E.CpuAnalysis.exclusive({ { id = "a", incl = 10 }, { id = "b", parent = "a", incl = 12 } })
    t.eq(ex.a, 0)
  end)

  t.case("addon kinds: game, library, self", function()
    local E = Fx.load()
    t.eq(E.CpuAnalysis.kindOf("Blizzard_TalentUI"), "game")
    t.eq(E.CpuAnalysis.kindOf("!LibStub"), "library")
    t.eq(E.CpuAnalysis.kindOf("Ace2"), "library")
    t.eq(E.CpuAnalysis.kindOf("EqDebug"), "self")
    t.eq(E.CpuAnalysis.kindOf("pfUI"), "addon")
  end)

  t.case("unknown inputs give no share instead of zero", function()
    local E = Fx.load()
    t.eq(E.CpuAnalysis.luaFrameShare(nil, 60, 16.7), nil)
    t.near(E.CpuAnalysis.luaFrameShare(100, 20, 50), 10, 0.01)
  end)
end

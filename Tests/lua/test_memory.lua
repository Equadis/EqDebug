local Fx = dofile("Tests/fixtures.lua")
return function(t)
  local function series(E, n, span, fn, start)
    local xs, ys = {}, {}
    for i = 1, n do xs[i] = (start or 150) + (i - 1) * span / n; ys[i] = fn(i, xs[i]) end
    return xs, ys
  end

  t.case("steady retained growth across many collections is a suspected leak", function()
    local E = Fx.load()
    local xs, ys = series(E, 20, 1200, function(i) return 1000 + i * 150 + (i % 3) * 5 end)
    local r = E.MemoryAnalysis.classify(xs, ys, 20)
    t.eq(r.class, "leak")
    t.eq(r.confidence, "likely")          -- never "measured": a leak is an inference
    t.ok(r.slopeKBMin > 100)
    t.ok(r.r2 > 0.9)
    t.ok(#r.evidence >= 3)
  end)

  t.case("growth that levels off is a cache, not a leak", function()
    local E = Fx.load()
    local xs, ys = series(E, 20, 1200, function(i) return 1000 + 3000 * (1 - math.exp(-i / 3)) end)
    local r = E.MemoryAnalysis.classify(xs, ys, 20)
    t.eq(r.class, "cache")
  end)

  t.case("high but flat memory is stable, and says so", function()
    local E = Fx.load()
    local xs, ys = series(E, 20, 1200, function(i) return 40000 + (i % 2) * 20 end)
    local r = E.MemoryAnalysis.classify(xs, ys, 20)
    t.eq(r.class, "stable")
    t.eq(r.confidence, "measured")
  end)

  t.case("growth inside the start-up window is normal initialisation", function()
    local E = Fx.load()
    local xs, ys = series(E, 4, 100, function(i) return 500 + i * 400 end, 10)
    local r = E.MemoryAnalysis.classify(xs, ys, 4)
    t.eq(r.class, "init")
  end)

  t.case("too few collections is inconclusive, not a leak", function()
    local E = Fx.load()
    local xs, ys = series(E, 4, 600, function(i) return 1000 + i * 500 end)
    local r = E.MemoryAnalysis.classify(xs, ys, 4)
    t.ok(r.class ~= "leak" or r.confidence == "inconclusive")
  end)

  t.case("high memory alone never makes a leak", function()
    local E = Fx.load()
    local xs, ys = series(E, 12, 900, function(i) return 90000 end)
    t.eq(E.MemoryAnalysis.classify(xs, ys, 12).class, "stable")
  end)

  t.case("sawtooth memory (allocate then collect) is not growth", function()
    local E = Fx.load()
    -- retained values are post-collection readings, so a sawtooth shows as flat
    local xs, ys = series(E, 16, 1200, function(i) return 5000 + math.fmod(i * 7, 11) end)
    t.eq(E.MemoryAnalysis.classify(xs, ys, 16).class, "stable")
  end)

  t.case("collection summary: frequency, reclaimed memory, correlation", function()
    local E = Fx.load()
    local gcs = {}
    for i = 1, 30 do
      gcs[i] = { t = i * 30, freed = 6000, preKB = 9000, postKB = 3000, allocSince = 6000, interval = 30, ms = 40, baselineMs = 16, spike = (i == 5) }
    end
    local g = E.MemoryAnalysis.gcSummary(gcs, 900)
    t.near(g.perMin, 2, 0.01)
    t.near(g.avgFreedKB, 6000, 0.01)
    t.near(g.allocRateKBs, 200, 0.01)
    t.eq(g.spikeCorrelated, 1)
    t.near(g.containedExcessMs, 24, 0.01)
    t.no(g.frequent)
  end)

  t.case("frequent collections are flagged", function()
    local E = Fx.load()
    local gcs = {}
    for i = 1, 40 do gcs[i] = { t = i * 5, freed = 100, allocSince = 100, interval = 5 } end
    t.ok(E.MemoryAnalysis.gcSummary(gcs, 200).frequent)
  end)

  t.case("churn levels", function()
    local E = Fx.load()
    t.eq(E.MemoryAnalysis.churnLevel(10), 0)
    t.eq(E.MemoryAnalysis.churnLevel(300), 2)
    t.eq(E.MemoryAnalysis.churnLevel(2000), 3)
    t.eq(E.MemoryAnalysis.churnLevel(nil), 0)
  end)
end

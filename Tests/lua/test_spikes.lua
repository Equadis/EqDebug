local Fx = dofile("Tests/fixtures.lua")
return function(t)
  local function fresh()
    local E = Fx.load()
    return E, E.Spikes.new()
  end
  local function steady(d, frames, ms, now)
    for i = 1, frames do now = now + ms / 1000; d:frame(ms, now) end
    return now
  end

  t.case("a single long frame becomes one incident with before/after fps", function()
    local E, d = fresh()
    local now = steady(d, 120, 16.7, 0)
    now = now + 0.12
    t.eq(d:frame(120, now), "start")
    now = steady(d, 60, 16.7, now)
    t.eq(#d.list, 1)
    local inc = d.list[1]
    t.eq(inc.sev, 3)                  -- 120 ms is severe
    t.near(inc.peak, 120, 0.01)
    t.near(inc.fpsBefore, 60, 1)
    t.near(inc.fpsAfter, 60, 1)
    t.near(inc.baseline, 60, 2)
    t.eq(#inc.preMs, 30)
  end)

  t.case("severity levels follow the documented thresholds", function()
    local E = Fx.load()
    local cfg = E.Spikes.defaults()
    t.eq(E.Spikes.classify(40, 16.7, cfg), 1)     -- > 33.3 and > 2x baseline
    t.eq(E.Spikes.classify(60, 16.7, cfg), 2)     -- > 50
    t.eq(E.Spikes.classify(150, 16.7, cfg), 3)    -- > 100
    t.eq(E.Spikes.classify(300, 16.7, cfg), 4)    -- freeze
    t.eq(E.Spikes.classify(30, 16.7, cfg), 0)
  end)

  t.case("consecutive affected frames are one incident", function()
    local E, d = fresh()
    local now = steady(d, 100, 16.7, 0)
    for i = 1, 5 do now = now + 0.08; d:frame(80, now) end
    now = steady(d, 100, 16.7, now)
    t.eq(#d.list, 1)
    t.eq(d.list[1].frames, 5)
    t.near(d.list[1].ms, 400, 1)
  end)

  t.case("a stable low framerate is not a stream of spikes", function()
    local E, d = fresh()
    steady(d, 600, 45, 0)             -- steady 22 fps
    t.eq(#d.list, 0)
    steady(d, 200, 52, 27)            -- steady 19 fps: above 50 ms, but no jump over baseline
    t.eq(#d.list, 0)
  end)

  t.case("a freeze is reported even when the baseline is low", function()
    local E, d = fresh()
    local now = steady(d, 100, 90, 0)
    d:frame(300, now + 0.3)
    d:flush()
    t.eq(#d.list, 1)
    t.eq(d.list[1].sev, 4)
  end)

  t.case("baseline is not dragged up by spikes", function()
    local E, d = fresh()
    local now = steady(d, 100, 16.7, 0)
    local before = d.baseline
    for i = 1, 20 do now = now + 0.2; d:frame(200, now); now = steady(d, 40, 16.7, now) end
    t.ok(d.baseline < before * 1.6, "baseline rose to " .. d.baseline)
    t.eq(#d.list, 20)
  end)

  t.case("incident storage is bounded and keeps the most severe", function()
    local E = Fx.load()
    local cfg = E.Spikes.defaults(); cfg.maxIncidents = 10
    local d = E.Spikes.new(cfg)
    local now = steady(d, 100, 16.7, 0)
    for i = 1, 40 do
      now = now + 0.2; d:frame(i == 25 and 400 or 120, now)
      now = steady(d, 40, 16.7, now)
    end
    t.eq(#d.list, 10)
    local found = false
    for _, inc in ipairs(d.list) do if inc.sev == 4 then found = true end end
    t.ok(found, "the freeze was dropped")
    t.ok(d.dropped >= 30)
  end)

  t.case("a long frame during warm-up does not poison the baseline", function()
    local E, d = fresh()
    d:frame(900, 0.9)                 -- loading hitch
    local now = steady(d, 100, 16.7, 0.9)
    t.ok(d.baseline < 30)
  end)
end

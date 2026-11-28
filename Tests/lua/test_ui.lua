local Fx = dofile("Tests/fixtures.lua")
local H = Fx.H
local Mock = H.Mock

local function Rows()
  local E = Fx.load()
  local function R(id, source, issue, cat, sev, score, extra)
    local r = { id = id, source = source, issue = issue, category = cat, severity = sev, score = score, scope = "addon",
                evidence = { "line one of evidence" }, incidents = {}, impact = score, impactText = tostring(score), action = "Do a thing." }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
  end
  return E, {
    R("a", "Alpha", "Sustained Lua CPU use", "fpsloss", 2, 60),
    R("b", "Beta", "Suspected memory leak", "leaks", 1, 40),
    R("c", "Gamma", "Lua error: bad thing", "errors", 0, 10, { scope = "game" }),
    R("d", "Alpha", "Event spam: BAG_UPDATE", "events", 1, 55, { combat = true }),
    R("e", "Delta", "Spike at 01:00", "spikes", 2, 70, { t = 60, incidents = { 4 }, combat = false }),
    R("f", "Lib", "Shared library overhead", "fpsloss", 1, 20, { scope = "library", trend = 0.5 }),
  }
end

local function Ids(list) local t = {} for i, r in ipairs(list) do t[i] = r.id end return table.concat(t, ",") end

return function(t)
  t.case("default sort is severity, then measured impact", function()
    local E, rows = Rows()
    local out = E.ViewModel.Apply(rows, E.ViewModel.defaultFilter(), 100)
    t.eq(Ids(out), "e,a,d,b,f,c")
  end)

  t.case("filter by category, severity and source type combine", function()
    local E, rows = Rows()
    local f = E.ViewModel.defaultFilter()
    f.category = "fpsloss"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a,f")
    f.minSeverity = 2
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a")
    f = E.ViewModel.defaultFilter(); f.scope = "library"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "f")
    f.scope = "game"; f.category = "errors"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "c")
    f.category = "spikes"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "")
  end)

  t.case("search matches source and issue, with tokens", function()
    local E, rows = Rows()
    local f = E.ViewModel.defaultFilter()
    f.text = "alpha"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a,d")
    f.text = "alpha spam"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "d")
    f.text = "sev:red"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "e,a")
    f.text = "cat:leak"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "b")
    f.text = "addon:beta"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "b")
    f.text = "ZZZ"
    t.eq(#E.ViewModel.Apply(rows, f, 100), 0)
  end)

  t.case("combat, period, addon and selected-incident filters", function()
    local E, rows = Rows()
    local f = E.ViewModel.defaultFilter()
    f.combat = "combat"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a,d,b,f,c")      -- not the out-of-combat spike
    f.combat = "ooc"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "e,a,b,f,c")
    f = E.ViewModel.defaultFilter(); f.addon = "Alpha"
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a,d")
    f = E.ViewModel.defaultFilter(); f.incident = 4
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "e")
    f = E.ViewModel.defaultFilter(); f.period = 60
    t.eq(Ids(E.ViewModel.Apply(rows, f, 500)), "a,d,b,f,c", "old incident rows must drop out")
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "e,a,d,b,f,c")
  end)

  t.case("sort by source, issue, impact and trend, both directions", function()
    local E, rows = Rows()
    local f = E.ViewModel.defaultFilter()
    f.sort, f.desc = "source", false
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "a,d,b,e,c,f")
    f.desc = true
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "f,c,e,b,a,d")
    f.sort, f.desc = "impact", true
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "e,a,d,b,f,c")
    f.desc = false
    t.eq(Ids(E.ViewModel.Apply(rows, f, 100)), "c,f,b,d,a,e")
    f.sort, f.desc = "trend", true
    t.eq(E.ViewModel.Apply(rows, f, 100)[1].id, "f")
    f.sort, f.desc = "issue", false
    t.eq(E.ViewModel.Apply(rows, f, 100)[1].id, "d")
  end)

  t.case("findings-only hides information rows", function()
    local E, rows = Rows()
    local f = E.ViewModel.defaultFilter(); f.findingsOnly = true
    t.no(Ids(E.ViewModel.Apply(rows, f, 100)):find("c"))
  end)

  t.case("expandable rows flatten into wrapped detail lines", function()
    local E, rows = Rows()
    rows[1].evidence = { string.rep("word ", 40) }
    local lines = E.ViewModel.Flatten(rows, { a = true }, 50)
    local kinds = {}
    for i, l in ipairs(lines) do kinds[#kinds + 1] = l.kind end
    t.eq(kinds[1], "row")
    local texts = 0
    for _, l in ipairs(lines) do
      if l.kind == "text" then texts = texts + 1; t.ok(#l.text <= 52, "line too long: " .. #l.text) end
    end
    t.ok(texts >= 4)
    local closed = E.ViewModel.Flatten(rows, {}, 50)
    t.eq(#closed, #rows)
  end)

  t.case("scroll offset is clamped", function()
    local E = Fx.load()
    t.eq(E.ViewModel.ClampOffset(-5, 100, 10), 0)
    t.eq(E.ViewModel.ClampOffset(500, 100, 10), 90)
    t.eq(E.ViewModel.ClampOffset(5, 3, 10), 0)
  end)

  t.case("graph aggregation: long recordings reduce to the column count without hiding a spike", function()
    local E = Fx.load()
    local s = E.Series.new()
    for i = 1, 3600 do
      local spike = (i == 1234)
      s:push(i, spike and 8 or 60, spike and 8 or 60, spike and 450 or 16.7, 40, 20000 + i, -1, -1, 0, 0, 0, spike and 1 or 0)
    end
    local part = E.GraphData.build(s, 0, 3600, 150)
    t.ok(part.n <= 150 and part.n >= 100)
    local worst, minFps, incs = 0, 1e9, 0
    for i = 1, part.n do
      worst = math.max(worst, part.ftmax[i]); minFps = math.min(minFps, part.fmin[i]); incs = incs + part.inc[i]
    end
    t.eq(worst, 450); t.eq(minFps, 8); t.eq(incs, 1)
    -- memory keeps its high mark inside a bucket
    local mmx = E.GraphData.stats(part, "memmax")
    local _, top = E.GraphData.stats(part, "memmax")
    t.eq(top, 23600)
  end)

  t.case("graph windows, scale, columns and unmeasured values", function()
    local E = Fx.load()
    local G = E.GraphData
    local t0, t1 = G.window(1000, 300)
    t.eq(t0, 700); t.eq(t1, 1000)
    t0, t1 = G.window(100, 300)
    t.eq(t0, 0); t.eq(t1, 100)
    t0, t1 = G.window(1000, 0)
    t.eq(t0, 0)
    local s = E.Series.new()
    for i = 1, 20 do s:push(i, 60, 60, 16, -1, 1000, -1, -1, 0, 0, 0, 0) end
    local part = G.build(s, 0, 20, 20)
    t.eq(G.scale(part, G.metric("latency")), nil, "unmeasured latency must not be scaled")
    t.eq(G.scale(part, G.metric("cpu")), nil)
    local sc = G.scale(part, G.metric("fps"))
    t.eq(sc.lo, 0); t.ok(sc.hi > 60)
    t.eq(G.columnAt(0, 300, 100), 1); t.eq(G.columnAt(299, 300, 100), 100); t.eq(G.columnAt(300, 300, 100), nil)
    t.eq(G.fraction(5, 0, 10), 0.5)
  end)

  t.case("incidents map to graph columns, most severe wins a shared column", function()
    local E = Fx.load()
    local s = E.Series.new()
    for i = 1, 100 do s:push(i, 60, 60, 16, 40, 1000, -1, -1, 0, 0, 0, 0) end
    local part = E.GraphData.build(s, 0, 100, 25)
    local incs = { { t = 10, sev = 1, peak = 40 }, { t = 11, sev = 3, peak = 120 }, { t = 80, sev = 2, peak = 60 } }
    local map = E.GraphData.incidentColumns(incs, part)
    local c = E.GraphData.columnOfTime(part, 10)
    t.eq(map[c], 2)
    t.eq(map[E.GraphData.columnOfTime(part, 80)], 3)
  end)

  t.case("the window builds, shows, and redraws on a mocked client", function()
    local E = H.boot({ db = { schema = 1, settings = { autoStart = true }, sessions = {} } })
    Mock.run(20, 30)
    Mock.frame(0.3)
    Mock.run(5, 30)
    SlashCmdList["EQDEBUG"]("")
    t.ok(E.UI.win and E.UI.win:IsShown())
    E.UI.Refresh()
    t.ok(#E.UI.lines >= 1, "no results drawn")
    -- every toolbar action runs without error
    for _, a in ipairs({ "pause", "pause", "troubleshoot", "troubleshoot", "history", "history", "gc", "save", "export" }) do
      E.UI.Tool(a)
    end
    E.UI.TogglePanel("settings")
    E.UI.TogglePanel("settings")
    E.UI.ShowAddon("HeavyAddon")
    E.UI.ClosePanel()
    E.UI.ApplyFilter()
    t.eq(E.UI.win.graph.settings.range, 300)
    E.UI.win.graph:SetRange(60)
    E.UI.win.graph:Toggle("cpu")
    E.UI.win.graph:Toggle("gc")
    E.UI.win.graph:Toggle("errors")     -- the fifth metric pushes the oldest out
    local on = 0
    for _ in pairs(E.UI.win.graph.settings.metrics) do on = on + 1 end
    t.ok(on <= 4, "more than four panels: " .. on)
  end)

  t.case("window size and position are remembered", function()
    local E = H.boot({ db = { schema = 1, settings = { autoStart = false, window = { w = 700, h = 600 } }, sessions = {} } })
    SlashCmdList["EQDEBUG"]("")
    t.eq(E.UI.win:GetWidth(), 700)
    t.eq(E.UI.win:GetHeight(), 600)
  end)

  t.case("widget text updates only when the numbers change", function()
    local E = H.boot({ db = { schema = 1, settings = { autoStart = true }, sessions = {} } })
    Mock.run(5, 60)
    local w = E.UI.widget
    t.ok(w.shownText and w.shownText:find("|"))
    local first = w.shownText
    local sets = 0
    local orig = w.text.SetText
    w.text.SetText = function(self, v) sets = sets + 1; return orig(self, v) end
    w:Tick(); w:Tick(); w:Tick()
    t.eq(sets, 0, "redrawn without a change")
  end)
end

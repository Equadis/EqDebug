local Fx = dofile("Tests/fixtures.lua")

local function Make(heavyCpu, fps, seconds)
  local s = Fx.session({ seconds = seconds or 600, fps = fps })
  Fx.cpu(s, "Suspect", function() return heavyCpu end)
  Fx.cpu(s, "Steady", function() return 5 end)
  return s
end

return function(t)
  t.case("with and without a suspect addon", function()
    local E = Fx.load()
    local a = Make(45, 40)
    local b = Make(0.1, 75)
    local ma, mb = E.Model.Analyze(a), E.Model.Analyze(b)
    local r = E.Compare.Run(ma, mb, a, b)
    local fps
    for _, m in ipairs(r.metrics) do if m.name == "Average fps" then fps = m end end
    t.near(fps.delta, 35, 1)
    t.ok(fps.pct > 80)
    t.eq(r.addons[1].name, "Suspect")
    t.ok(r.addons[1].cpuDelta < -40)
    local joined = table.concat(r.verdict, " ")
    t.ok(joined:find("Average fps differs"))
    t.ok(joined:find("Suspect CPU differs"))
  end)

  t.case("the comparison never claims cause", function()
    local E = Fx.load()
    local a, b = Make(45, 40), Make(0.1, 75)
    local r = E.Compare.Run(E.Model.Analyze(a), E.Model.Analyze(b), a, b)
    local text = table.concat(r.verdict, " ") .. " " .. table.concat(r.caution, " ")
    t.no(text:lower():find("caused by") or text:lower():find("is the cause") or text:lower():find("conflict confirmed"))
    t.ok(text:find("does not prove"))
  end)

  t.case("short, mismatched or differently moded recordings are cautioned", function()
    local E = Fx.load()
    local a = Make(10, 60, 60)
    local b = Fx.session({ seconds = 900, mode = "monitor" })
    local r = E.Compare.Run(E.Model.Analyze(a), E.Model.Analyze(b), a, b)
    local text = table.concat(r.caution, " ")
    t.ok(text:find("shorter than two minutes"))
    t.ok(text:find("different modes"))
    t.ok(text:find("differ greatly in length"))
  end)

  t.case("similar recordings report no meaningful difference", function()
    local E = Fx.load()
    local a, b = Make(10, 60), Make(10, 61)
    local r = E.Compare.Run(E.Model.Analyze(a), E.Model.Analyze(b), a, b)
    t.ok(table.concat(r.verdict, " "):find("within"))
  end)

  t.case("an addon present in only one session is named", function()
    local E = Fx.load()
    local a = Make(10, 60)
    local b = Fx.session({ seconds = 600 })
    Fx.cpu(b, "Steady", function() return 5 end)
    local r = E.Compare.Run(E.Model.Analyze(a), E.Model.Analyze(b), a, b)
    local found
    for _, x in ipairs(r.addons) do if x.name == "Suspect" then found = x end end
    t.eq(found.onlyIn, "A")
    t.ok(table.concat(r.verdict, " "):find("appears only in session A"))
  end)
end

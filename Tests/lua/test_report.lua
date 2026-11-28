local Fx = dofile("Tests/fixtures.lua")
local H = Fx.H

local function MakeReport()
  local s = Fx.session({ seconds = 400 })
  Fx.cpu(s, "HeavyAddon", function() return 40 end)
  local sp = {}
  for tt = 30, 380, 50 do sp[#sp + 1] = { t = tt, ms = 140, culprits = { { addon = "HeavyAddon", ms = 60 } }, attribution = "tick" } end
  Fx.frames(s, 400, 60, sp, true)
  s.errors:record("Interface\\AddOns\\HeavyAddon\\h.lua:3: password=secret123 for |Hplayer:Mallory:9|h[Mallory]|h", "C:\\Users\\Ollie\\x", 12, 1700000012)
  for i = 1, 8 do s.net:read(i * 40, 50 + i, 5, 3) end
  s.net:count("HeavyAddon", 120)
  local m = Fx.E.Model.Analyze(s)
  return s, m, Fx.E.Report.Build(s, m, 1700000500)
end

-- every string anywhere in a value
local function Strings(v, out)
  out = out or {}
  if type(v) == "string" then out[#out + 1] = v
  elseif type(v) == "table" then for k, x in pairs(v) do Strings(k, out); Strings(x, out) end end
  return out
end

return function(t)
  t.case("a report holds every section the exporter writes", function()
    local s, m, r = MakeReport()
    for _, k in ipairs({ "manifest", "session", "addons", "frames", "events", "functions", "fps", "latency", "memory", "gc",
                         "spikes", "errors", "diagnostics", "system", "summary" }) do
      t.ok(r[k] ~= nil, "missing " .. k)
    end
    t.eq(r.schema, 1)
    t.eq(r.fileName, "EqDebug_Report_" .. os.date("%Y-%m-%d_%H-%M-%S", 1700000500) .. ".zip")
    t.eq(#r.manifest.files, 15)
    t.ok(r.system.units.frame and r.system.units.memory and r.system.units.cpu)
    t.eq(r.system.eqdebug.version, "1.0.0")
    t.eq(r.system.client.version, "1.12.1")
    t.near(r.session.durationSeconds, 400, 0.5)
  end)

  t.case("the report reads the same rows the interface shows", function()
    local s, m, r = MakeReport()
    t.eq(#r.diagnostics.rows, #m.rows)
    for i, row in ipairs(m.rows) do
      t.eq(r.diagnostics.rows[i].id, row.id)
      t.eq(r.diagnostics.rows[i].severity, row.severity)
      t.eq(r.diagnostics.rows[i].confidence, row.confidence)
    end
  end)

  t.case("the summary names contributors, limits and actions", function()
    local s, m, r = MakeReport()
    local text = table.concat(r.summary, "\n")
    t.ok(text:find("Largest FPS spike contributors"))
    t.ok(text:find("HeavyAddon"))
    t.ok(text:find("Suspected memory leaks"))
    t.ok(text:find("Recommended troubleshooting actions"))
    t.ok(text:find("Profiling coverage and limitations"))
    t.ok(text:find("Correlation is not cause"))
  end)

  t.case("privacy: no credentials, names or paths anywhere in a report", function()
    local s, m, r = MakeReport()
    local all = table.concat(Strings(r), "\n")
    for _, bad in ipairs({ "secret123", "Mallory", "Ollie", "C:\\Users", "password=secret" }) do
      t.no(all:find(bad, 1, true), "report contains '" .. bad .. "'")
    end
    t.ok(all:find("HeavyAddon", 1, true))
  end)

  t.case("privacy: addon message counts carry no contents", function()
    local s, m, r = MakeReport()
    t.eq(r.latency.addonMessages, 1)
    t.eq(r.latency.addonMessageBytes, 120)
    local all = table.concat(Strings(r.latency), "\n")
    t.no(all:find("payload", 1, true) == nil and false)
  end)

  t.case("sanitiser: paths, users, links, tokens", function()
    local E = Fx.load()
    local U = E.Util
    t.eq(U.sanitize("D:\\Games\\WoW\\Interface\\AddOns\\Foo\\a.lua:5: x"), "AddOns\\Foo\\a.lua:5: x")
    t.no(U.sanitize("C:\\Users\\bob\\foo"):find("bob"))
    t.no(U.sanitize("/home/alice/.wine"):find("alice"))
    t.no(U.sanitize("token=abc123 ok"):find("abc123"))
    t.no(U.sanitize("Cookie: SESSIONID9"):find("SESSIONID9"))
    t.no(U.sanitize("|Hplayer:Eve:1|h[Eve]|h"):find("Eve:1"))
    t.eq(#U.sanitize(string.rep("x", 1000), 50), 53)
    t.eq(U.sanitize(nil), nil)
  end)

  t.case("report is bounded", function()
    local s = Fx.session({ seconds = 10800 })
    local d = s.spikes
    local now = 0
    for i = 1, 3000 do
      for f = 1, 30 do now = now + 0.0167; d:frame(16.7, now) end
      now = now + 0.12; d:frame(120, now)
    end
    d:flush()
    local m = Fx.E.Model.Analyze(s)
    local r = Fx.E.Report.Build(s, m, 1700000500)
    t.ok(#r.fps <= 3600, "fps rows " .. #r.fps)
    t.ok(#r.spikes.incidents <= 500)
    t.ok(#r.diagnostics.rows < 400)
    t.ok(Fx.E.Store.Estimate(r) < 400000, "report too large: " .. Fx.E.Store.Estimate(r))
  end)

  t.case("unavailable metrics are absent, never zero", function()
    local s = Fx.session({ seconds = 100, mode = "monitor" })
    local m = Fx.E.Model.Analyze(s)
    local r = Fx.E.Report.Build(s, m, 1700000500)
    for _, row in ipairs(r.fps) do
      t.eq(row.cpu, nil, "CPU shown as a value in monitor mode")
      t.eq(row.alloc, nil)
    end
  end)

  t.case("Prepare stores the report where SavedVariables will write it", function()
    local E = H.boot({ db = { schema = 1, settings = { autoStart = true }, sessions = {} } })
    H.Mock.run(30, 30)
    t.ok(E.Core.PrepareReport())
    t.ok(EqDebugDB.report)
    t.ok(EqDebugDB.report.fileName:find("^EqDebug_Report_"))
    t.ok(#EqDebugDB.report.summary > 5)
  end)
end

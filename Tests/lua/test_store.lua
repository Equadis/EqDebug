local Fx = dofile("Tests/fixtures.lua")
local H = Fx.H

local function MakeSession(seconds, mode)
  local s = Fx.session({ seconds = seconds or 300, mode = mode })
  Fx.cpu(s, "HeavyAddon", function() return 30 end)
  local sp = {}
  for tt = 20, (seconds or 300) - 10, 40 do sp[#sp + 1] = { t = tt, ms = 130, culprits = { { addon = "HeavyAddon", ms = 55 } }, attribution = "tick" } end
  Fx.frames(s, (seconds or 300), 60, sp, true)
  s.errors:record("Interface\\AddOns\\HeavyAddon\\h.lua:3: bad", nil, 12, 1700000012)
  s.net:read(30, 60, 1, 1); s.net:read(90, 80, 1, 1)
  return s
end

return function(t)
  t.case("a saved session survives the round trip through plain tables", function()
    local s = MakeSession(300)
    local E = Fx.E
    local pack = E.Store.Pack(s)
    local back = E.Store.Unpack(pack)
    t.eq(#back.spikes.list, #s.spikes.list)
    t.eq(back.spikes.list[1].culprits[1].addon, "HeavyAddon")
    t.near(back.spikes.list[1].peak, s.spikes.list[1].peak, 0.01)
    t.eq(back.errors.list[1].count, 1)
    t.eq(back.net.n, 2)
    t.eq(back.addons.HeavyAddon.ring.n, s.addons.HeavyAddon.ring.n)
    t.eq(back.meta.name, s.meta.name)
    t.ok(back.series:count() > 100)
    -- the analysis of the loaded session matches the live one
    local a, b = E.Model.Analyze(s), E.Model.Analyze(back)
    t.eq(b.byId["cpu:HeavyAddon"].severity, a.byId["cpu:HeavyAddon"].severity)
    t.eq(b.summary.incidents, a.summary.incidents)
  end)

  t.case("a pack holds only plain data (no functions, tables as keys or cycles)", function()
    local s = MakeSession(200)
    local pack = Fx.E.Store.Pack(s)
    local seen = {}
    local function Walk(v, path)
      local tv = type(v)
      t.ok(tv == "number" or tv == "string" or tv == "boolean" or tv == "table", path .. " is a " .. tv)
      if tv == "number" then t.ok(v == v and v ~= 1 / 0 and v ~= -1 / 0, path .. " not finite") end
      if tv == "table" then
        t.no(seen[v], "shared or cyclic table at " .. path)
        seen[v] = true
        for k, x in pairs(v) do
          t.ok(type(k) == "string" or type(k) == "number", path .. " has a " .. type(k) .. " key")
          Walk(x, path .. "." .. tostring(k))
        end
      end
    end
    Walk(pack, "pack")
  end)

  t.case("series are thinned for storage but keep the worst frame", function()
    local s = Fx.session({ seconds = 7000 })
    s.series:push(7001, 5, 3, 333, 40, 20000, -1, -1, 0, 0, 0, 1)
    local pack = Fx.E.Store.Pack(s)
    t.ok(pack.series.n <= 1800, "rows: " .. pack.series.n)
    local worst = 0
    for i = 1, pack.series.n do if pack.series.cols.ftmax[i] > worst then worst = pack.series.cols.ftmax[i] end end
    t.near(worst, 333, 1)
  end)

  t.case("retention keeps the newest sessions", function()
    local E = Fx.load()
    local db = E.Store.Migrate({})
    for i = 1, 14 do
      local s = E.Session.new(db.settings, 1700000000 + i, "monitor")
      s.meta.duration = 100; s.meta.name = "S" .. i
      for q = 1, 20 do s.series:push(q, 60, 60, 16, 40, 1000, -1, -1, 0, 0, 0, 0) end
      E.Store.Save(db, s, db.settings.retention)
    end
    t.eq(#db.sessions, 10)
    t.eq(db.sessions[1].meta.name, "S5")
    t.eq(db.sessions[10].meta.name, "S14")
  end)

  t.case("saving the same session again replaces it", function()
    local E = Fx.load()
    local db = E.Store.Migrate({})
    local s = E.Session.new(db.settings, 1700000000, "monitor")
    for q = 1, 20 do s.series:push(q, 60, 60, 16, 40, 1000, -1, -1, 0, 0, 0, 0) end
    E.Store.Save(db, s); E.Store.Save(db, s)
    t.eq(#db.sessions, 1)
  end)

  t.case("rename, delete and list", function()
    local E = Fx.load()
    local db = E.Store.Migrate({})
    local ids = {}
    for i = 1, 3 do
      local s = E.Session.new(db.settings, 1700000000 + i * 1000, "monitor")
      for q = 1, 20 do s.series:push(q, 60, 60, 16, 40, 1000, -1, -1, 0, 0, 0, 0) end
      E.Store.Save(db, s)
      ids[i] = s.meta.id
    end
    t.ok(E.Store.Rename(db, ids[2], "  before the patch "))
    t.eq(E.Store.Get(db, ids[2]).meta.name, "before the patch")
    t.no(E.Store.Rename(db, ids[2], "   "))
    t.ok(E.Store.Delete(db, ids[1]))
    t.no(E.Store.Delete(db, ids[1]))
    local list = E.Store.List(db)
    t.eq(#list, 2)
    t.eq(list[1].name ~= nil, true)
  end)

  t.case("migration: an empty or legacy database becomes the current schema", function()
    local E = Fx.load()
    local db = E.Store.Migrate(nil)
    t.eq(db.schema, 1); t.ok(db.settings.window); t.eq(db.sessions[1], nil)
    local legacy = E.Store.Migrate({ widget = false })
    t.eq(legacy.schema, 1)
    t.no(legacy.settings.widget.shown)
    t.eq(legacy.widget, nil)
    -- running it twice changes nothing
    local again = E.Store.Migrate(legacy)
    t.eq(again.schema, 1)
    t.no(again.settings.widget.shown)
  end)

  t.case("migration fills settings added in later versions and keeps user values", function()
    local E = Fx.load()
    local db = E.Store.Migrate({ schema = 1, sessions = {}, settings = { mode = "profile", window = { w = 800 } } })
    t.eq(db.settings.mode, "profile")
    t.eq(db.settings.window.w, 800)
    t.ok(db.settings.window.h)
    t.ok(db.settings.retention.maxSessions)
  end)

  t.case("a database from a newer EqDebug is left untouched", function()
    local E = Fx.load()
    local db = E.Store.Migrate({ schema = 99, sessions = { { meta = { id = 1 } } }, future = true })
    t.ok(db.readOnlyNewer)
    t.eq(db.schema, 99)
    t.ok(db.future)
  end)

  t.case("a long recording stays within bounds in memory", function()
    local E = Fx.load()
    local s = E.Session.new(nil, 1700000000, "monitor")
    for i = 1, 40000 do s.series:push(i, 60, 55, 20, 40, 10000 + i, -1, -1, 0, 0, 0, 0) end
    t.ok(s.series:count() < 7200 + 600 + 4320, "rows: " .. s.series:count())
    t.ok(s.series.folded > 20000)
    local first = s.series:row(1, {})
    t.eq(first.t, 1)
    local last = s.series:row(s.series:count(), {})
    t.eq(last.t, 40000)
  end)

  t.case("folding keeps the worst second of every bucket", function()
    local E = Fx.load()
    local s = E.Series.new({ fineCap = 100, chunk = 50, bucket = 10 })
    for i = 1, 150 do
      local bad = (i == 33)
      s:push(i, bad and 5 or 60, bad and 5 or 60, bad and 400 or 16, bad and 900 or 40, 1000, -1, -1, bad and 1 or 0, 0, 0, bad and 1 or 0)
    end
    t.ok(s.folded >= 50)
    local part = s:range(0, 1000, 5)
    local worstFt, worstLat, gc, inc = 0, 0, 0, 0
    for i = 1, part.n do
      worstFt = math.max(worstFt, part.ftmax[i]); worstLat = math.max(worstLat, part.lat[i])
      gc = gc + part.gc[i]; inc = inc + part.inc[i]
    end
    t.eq(worstFt, 400); t.eq(worstLat, 900); t.eq(gc, 1); t.eq(inc, 1)
  end)

  t.case("the real addon saves on logout and the data is in EqDebugDB", function()
    local E = H.boot({ db = { schema = 1, settings = { autoStart = true }, sessions = {} } })
    H.Mock.run(25, 30)
    t.eq(E.Profiler.state, "recording")
    H.Mock.fire("PLAYER_LOGOUT")
    t.eq(E.Profiler.state, "idle")
    t.eq(#EqDebugDB.sessions, 1)
    t.ok(EqDebugDB.sessions[1].series.n >= 20)
    t.ok(EqDebugDB.sessions[1].diag.summary)
  end)

  t.case("truncate keeps table length right (Lua 5.0 stores it apart from the keys)", function()
    local E = Fx.load()
    local list = { 1, 2, 3, 4, 5, 6, 7 }
    E.Util.truncate(list, 3)
    t.eq(table.getn(list), 3)
    t.eq(list[4], nil)
    E.Util.truncate(list, 10)
    t.eq(table.getn(list), 3)
    local r = E.Util.Ring.new(4)
    for i = 1, 6 do r:push(i) end
    local out = { 9, 9, 9, 9, 9, 9 }
    r:toArray(out)
    t.eq(table.getn(out), 4)
    t.eq(out[1], 3)
  end)
end

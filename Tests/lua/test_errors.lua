local H = dofile("Tests/harness.lua")
local Fx = dofile("Tests/fixtures.lua")
local function boot() return H.boot({ db = { schema = 1, settings = { autoStart = false }, sessions = {} } }) end
return function(t)
  t.case("repeated errors are deduplicated with first and last occurrence", function()
    local E = Fx.load()
    local s = E.Errors.new()
    for i = 1, 50 do s:record("Interface\\AddOns\\Alpha\\a.lua:12: boom", nil, i, 1700000000 + i) end
    t.eq(#s.list, 1)
    t.eq(s.list[1].count, 50)
    t.eq(s.list[1].first, 1)
    t.eq(s.list[1].last, 50)
    t.eq(s.list[1].addon, "Alpha")
    t.eq(s.total, 50)
  end)

  t.case("distinct errors are capped and the overflow is counted", function()
    local E = Fx.load()
    local s = E.Errors.new()
    for i = 1, 500 do s:record("error number " .. i, nil, i) end
    t.eq(#s.list, 100)
    t.eq(s.overflow, 400)
    t.eq(s.total, 500)
  end)

  t.case("error spam is detected by rate", function()
    local E = Fx.load()
    local s = E.Errors.new()
    for i = 1, 600 do s:record("spam", nil, i * 0.1) end     -- 10 per second
    s:record("rare", nil, 5)
    local spam = s:spammers()
    t.eq(#spam, 1)
    t.eq(spam[1].msg, "spam")
  end)

  t.case("messages and stacks are sanitised", function()
    local E = Fx.load()
    local s = E.Errors.new()
    s:record("C:\\Users\\Ollie\\Games\\Interface\\AddOns\\Alpha\\a.lua:1: password=hunter2 failed for |Hplayer:Bob:1|h[Bob]|h", "stack at /home/ollie/x", 1)
    local e = s.list[1]
    t.no(e.msg:find("Ollie")); t.no(e.msg:find("hunter2")); t.no(e.msg:find("Bob:1"))
    t.no(e.stack:find("ollie"))
    t.ok(e.msg:find("Alpha"))
  end)

  t.case("handler chains to the previous handler and installs once", function()
    local E = boot()
    local Errors = E.Errors
    local got = {}
    t.ok(Errors.Install(function(msg) got[#got + 1] = msg end))
    t.no(Errors.Install(function(msg) got[#got + 1] = msg end), "second install must not wrap again")
    H.Mock.lastError = nil
    H.Mock.errHandler("oops")
    t.eq(H.Mock.lastError, "oops", "previous handler was not called")
    t.eq(#got, 1)
  end)

  t.case("an error inside the sink does not recurse", function()
    local E = boot()
    local Errors = E.Errors
    local calls = 0
    Errors.Install(function(msg)
      calls = calls + 1
      H.Mock.errHandler("inner")        -- the sink triggers the handler again
      error("sink failed")
    end)
    H.Mock.errHandler("outer")
    t.eq(calls, 1)
  end)

  t.case("disabled handler stays in the chain and does no work", function()
    local E = boot()
    local Errors = E.Errors
    local calls = 0
    Errors.Install(function() calls = calls + 1 end)
    Errors.Disable()
    H.Mock.lastError = nil
    H.Mock.errHandler("x")
    t.eq(calls, 0)
    t.eq(H.Mock.lastError, "x")
  end)
end

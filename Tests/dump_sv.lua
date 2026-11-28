-- Drives the real addon in the mocked client, then writes EqDebugDB the way the
-- 1.12 client writes SavedVariables, so the Python exporter is tested against
-- text produced by the Lua side and not against hand-made samples.
--
--   luajit Tests/dump_sv.lua OUT.lua [scenario]

local out = arg[1] or "EqDebug.lua"
local scenario = arg[2] or "full"
local H = dofile("Tests/harness.lua")
local Mock = H.Mock

local E = H.boot({ classic = true, profiler = true, scriptProfile = true,
                   db = { schema = 1, settings = { autoStart = false, mode = "profile" }, sessions = {} } })

local function Run(name, seconds, spikeEvery)
  E.Core.SetMode("profile")
  E.Core.Record()
  local s = E.Core.session
  for sec = 1, seconds do
    Mock.cpu.Alpha = (Mock.cpu.Alpha or 0) + 25
    Mock.net = { 4, 2, 40 + math.floor(sec / 20) * 5 }
    Mock.mem = Mock.mem + 150
    if sec % 15 == 0 then Mock.mem = Mock.mem - 900; Mock.thr = Mock.thr + 100 end
    if spikeEvery and sec % spikeEvery == 0 then
      Mock.tick = { Alpha = 90, Beta = 4 }
      Mock.frame(0.18)
      Mock.tick = nil
    end
    Mock.run(0.99, 60)
    if sec == 10 then
      Mock.errHandler("Interface\\AddOns\\Alpha\\a.lua:7: attempt to index a nil value (password=hunter2) C:\\Users\\Ollie\\x")
    end
  end
  s.meta.name = name
  E.Core.Stop()
end

Run("first run", 70, 20)
if scenario == "full" then
  Run("second run", 70, 35)
  E.Core.PrepareReport()
end

-- [[ serializer in the 1.12 SavedVariables format ]]
local function Str(s)
  s = s:gsub("\\", "\\\\"):gsub("\"", "\\\""):gsub("\n", "\\n"):gsub("\r", "\\r")
  s = s:gsub("[%c]", function(c) return string.format("\\%03d", c:byte()) end)
  return "\"" .. s .. "\""
end

local function Num(n)
  if n == math.floor(n) and math.abs(n) < 1e15 then return string.format("%d", n) end
  return string.format("%.14g", n)
end

local function Ser(v, depth, buf)
  local t = type(v)
  if t == "string" then buf[#buf + 1] = Str(v)
  elseif t == "number" then buf[#buf + 1] = Num(v)
  elseif t == "boolean" then buf[#buf + 1] = tostring(v)
  elseif t == "table" then
    buf[#buf + 1] = "{\n"
    local pad = string.rep("\t", depth + 1)
    local n = #v
    for i = 1, n do
      buf[#buf + 1] = pad
      Ser(v[i], depth + 1, buf)
      buf[#buf + 1] = ", -- [" .. i .. "]\n"
    end
    local keys = {}
    for k in pairs(v) do
      if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      buf[#buf + 1] = pad .. "["
      Ser(k, depth + 1, buf)
      buf[#buf + 1] = "] = "
      Ser(v[k], depth + 1, buf)
      buf[#buf + 1] = ",\n"
    end
    buf[#buf + 1] = string.rep("\t", depth) .. "}"
  end
end

local buf = { "\nEqDebugDB = " }
Ser(EqDebugDB, 0, buf)
buf[#buf + 1] = "\n"
local f = assert(io.open(out, "wb"))
f:write(table.concat(buf))
f:close()
print("wrote " .. out .. " (" .. #table.concat(buf) .. " bytes)")

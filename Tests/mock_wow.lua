-- A mocked Vanilla 1.12 client for EqDebug's tests.
--
-- The suite runs on LuaJIT (Lua 5.1), the game on Lua 5.0. This file adds the
-- 5.0-era globals the addon uses and a scriptable game: clock, memory counter,
-- addons, frames, events. It is NOT the game. Passing tests are evidence about the
-- logic only; see Docs/TESTING.md for what needs a real client.

local Mock = {}

-- 5.0 library functions missing from LuaJIT
table.getn = table.getn or function(t) return #t end
math.mod = math.mod or math.fmod
string.gfind = string.gfind or string.gmatch

function Mock.reset(opts)
  opts = opts or {}
  -- remove everything the addon defined
  EqDebug, EqDebugDB = nil, nil
  Mock.now = 1000
  Mock.mem, Mock.thr = 4000, 8000
  Mock.chat = {}
  Mock.frames = {}
  Mock.events = {}
  Mock.cvars = { scriptProfile = opts.scriptProfile and "1" or "0" }
  Mock.addons = opts.addons or {
    { name = "Alpha", title = "Alpha", loaded = true },
    { name = "Beta", title = "Beta", loaded = true },
    { name = "Blizzard_TalentUI", title = "Talents", loaded = true },
  }
  Mock.cpu, Mock.memByAddon = {}, {}
  Mock.fps = 60
  Mock.net = { 1, 2, 40 }
  Mock.errHandler = function(m) Mock.lastError = m end
  Mock.combat = false

  GetTime = function() return Mock.now end
  gcinfo = function() return Mock.mem, Mock.thr end
  collectgarbage = function() Mock.mem = Mock.baseMem or 3000; Mock.thr = Mock.thr + 1 end
  GetFramerate = function() return Mock.fps end
  GetNetStats = function() return Mock.net[1], Mock.net[2], Mock.net[3] end
  debugprofilestop = function() Mock.prof = (Mock.prof or 0) + 0.01; return Mock.prof end
  debugstack = function() return "Interface\\AddOns\\Alpha\\Alpha.lua:10: in function `x'" end
  geterrorhandler = function() return Mock.errHandler end
  seterrorhandler = function(f) Mock.errHandler = f end
  GetBuildInfo = function() return "1.12.1", "5875", "Sep 19 2006", 11200 end
  date = os.date
  time = os.time
  UIParent = nil
  DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) Mock.chat[#Mock.chat + 1] = m end }
  SlashCmdList = {}
  getglobal = function(n) return _G[n] end
  setglobal = function(n, v) _G[n] = v end
  GetCVar = function(n) return Mock.cvars[n] end
  SetCVar = function(n, v) Mock.cvars[n] = tostring(v) end
  ReloadUI = function() Mock.reloaded = true end
  GetNumAddOns = function() return #Mock.addons end
  GetAddOnInfo = function(i) local a = Mock.addons[i]; return a.name, a.title, "" end
  IsAddOnLoaded = function(i)
    if type(i) == "number" then return Mock.addons[i] and Mock.addons[i].loaded end
    for _, a in ipairs(Mock.addons) do if a.name == i then return a.loaded end end
  end

  -- ClassicAPI surface, only when asked
  UpdateAddOnMemoryUsage, GetAddOnMemoryUsage = nil, nil
  UpdateAddOnCPUUsage, GetAddOnCPUUsage = nil, nil
  GetFrameCPUUsage, GetFunctionCPUUsage, GetEventCPUUsage, GetScriptCPUUsage, ResetCPUUsage = nil, nil, nil, nil, nil
  EnumerateFrames, _classicapi_GcTagOf, ClassicAPI = nil, nil, nil
  C_AddOnProfiler, Enum = nil, nil
  LE_SCRIPT_BINDING_TYPE_INTRINSIC_PRECALL, LE_SCRIPT_BINDING_TYPE_INTRINSIC_POSTCALL = nil, nil
  if opts.classic then
    ClassicAPI = {}
    UpdateAddOnMemoryUsage = function() end
    GetAddOnMemoryUsage = function(i)
      local name = type(i) == "number" and Mock.addons[i].name or i
      return Mock.memByAddon[name] or 100
    end
    UpdateAddOnCPUUsage = function() end
    GetAddOnCPUUsage = function(i)
      local name = type(i) == "number" and Mock.addons[i].name or i
      return Mock.cpu[name] or 0
    end
    GetFrameCPUUsage = function() return 0, 0 end
    GetFunctionCPUUsage = function() return 0, 0 end
    GetEventCPUUsage = function() return 0, 0 end
    GetScriptCPUUsage = function() return 0 end
    ResetCPUUsage = function() for k in pairs(Mock.cpu) do Mock.cpu[k] = 0 end end
    EnumerateFrames = function() return nil end
    _classicapi_GcTagOf = function() return nil end
    LE_SCRIPT_BINDING_TYPE_INTRINSIC_PRECALL, LE_SCRIPT_BINDING_TYPE_INTRINSIC_POSTCALL = 1, 2
  end
  if opts.profiler then
    C_AddOnProfiler = { GetAddOnMetric = function(name, metric) return (Mock.tick and Mock.tick[name]) or 0 end }
    Enum = { AddOnProfilerMetric = { SessionAverageTime = 0, RecentAverageTime = 1, LastTime = 3 } }
  end
end

-- [[ frames ]]

local Frame = {}
Frame.__index = function(t, k)
  local v = rawget(Frame, k)
  if v ~= nil then return v end
  -- a method name (capitalised) is a no-op that chains; a field is just nil
  if type(k) == "string" and string.find(k, "^%u") then return function(self) return self end end
  return nil
end

function Frame:SetScript(name, fn) self.scripts[name] = fn end
function Frame:GetScript(name) return self.scripts[name] end
function Frame:HookScript(name, fn) self.hooks[#self.hooks + 1] = { name, fn } end
function Frame:RegisterEvent(e) self.registered[e] = true end
function Frame:UnregisterEvent(e) self.registered[e] = nil end
function Frame:UnregisterAllEvents() self.registered = {} end
function Frame:RegisterAllEvents() self.all = true end
function Frame:Show() self.shown = true; local f = self.scripts.OnShow; if f then f() end end
function Frame:Hide() self.shown = false; local f = self.scripts.OnHide; if f then f() end end
function Frame:IsShown() return self.shown end
function Frame:SetShown(v) if v then self:Show() else self:Hide() end end
function Frame:SetText(t) self.text = t end
function Frame:GetText() return self.text or "" end
function Frame:GetWidth() return self.w or 100 end
function Frame:GetHeight() return self.h or 20 end
function Frame:SetWidth(w) self.w = w end
function Frame:SetHeight(h) self.h = h end
function Frame:SetSize(w, h) self.w, self.h = w, h end
function Frame:GetStringWidth() return string.len(self.text or "") * 6 end
function Frame:GetName() return self.name end
function Frame:GetObjectType() return "Frame" end
function Frame:GetDebugName() return self.name or "" end
function Frame:CreateTexture() return Mock.newFrame(nil, self) end
function Frame:CreateFontString() return Mock.newFrame(nil, self) end
function Frame:GetParent() return self.parent end
function Frame:GetCenter() return 100, 100 end
function Frame:GetLeft() return 0 end
function Frame:GetTop() return 100 end
function Frame:GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
function Frame:IsVisible() return self.shown end
function Frame:GetNumPoints() return 1 end
function Frame:GetText2() return self.text end
function Frame:GetChecked() return self.checked end
function Frame:SetChecked(v) self.checked = v and true or false end
function Frame:GetFrameLevel() return 1 end
function Frame:GetAlpha() return 1 end
function Frame:HasFocus() return false end

function Mock.newFrame(name, parent)
  local f = setmetatable({ name = name, parent = parent, scripts = {}, hooks = {}, registered = {}, shown = true, kids = {} }, Frame)
  Mock.frames[#Mock.frames + 1] = f
  if name then _G[name] = f end
  return f
end

function Mock.install()
  CreateFrame = function(kind, name, parent) return Mock.newFrame(name, parent) end
  UIParent = Mock.newFrame("UIParent")
  GameTooltip = Mock.newFrame("GameTooltip")
  GameTooltip.AddLine = function() end
  GameTooltip.AddDoubleLine = function() end
  GameTooltip.SetOwner = function() end
  GameTooltip.SetText = function() end
  GetCursorPosition = function() return 100, 100 end
  GetScreenWidth = function() return 1920 end
  GetScreenHeight = function() return 1080 end
  CreateColor = nil
end

-- deliver a game event to every frame registered for it
function Mock.fire(ev, a1, a2, a3)
  for _, f in ipairs(Mock.frames) do
    if (f.registered[ev] or (f.all and ev)) and f.scripts.OnEvent then
      event, arg1, arg2, arg3 = ev, a1, a2, a3
      f.scripts.OnEvent(f, ev, a1, a2, a3)
    end
  end
end

-- one rendered frame: advance the clock and run every shown OnUpdate
function Mock.frame(dt)
  Mock.now = Mock.now + dt
  for _, f in ipairs(Mock.frames) do
    if f.shown and f.scripts.OnUpdate then
      arg1 = dt
      f.scripts.OnUpdate(f, dt)
    end
  end
end

-- run frames at a steady rate for `seconds`
function Mock.run(seconds, fps, onFrame)
  local dt = 1 / (fps or 60)
  local n = math.floor(seconds * (fps or 60))
  for i = 1, n do
    if onFrame then onFrame(i, dt) end
    Mock.frame(dt)
  end
end

return Mock

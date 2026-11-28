-- EqDebug: Deep Scan. Frame, event and function attribution (needs ClassicAPI).
--
-- Method ported from brues-code/pfDebug track.lua and tabs/globals.lua (MIT,
-- (c) 2018 Shagu): EnumerateFrames with GetFrameCPUUsage deltas, intrinsic
-- PRECALL/POSTCALL hooks that measure allocation around OnUpdate and OnEvent
-- scripts, an event capture frame, GetFunctionCPUUsage over the global
-- namespace, and ownership from _classicapi_GcTagOf. See THIRD_PARTY_NOTICES.md.
--
-- The hooks never replace a handler, so GetScript and SetScript keep working,
-- and they cannot be removed until the next reload. Because of that every hook
-- body starts with `if not active then return end`: outside Deep Scan the hooks
-- exist but do nothing. A frame is hooked at most once (hooked[frame]).

local E = EqDebug
local U = E.Util
local Compat = E.Compat
local D = {}
E.Deep = D

local getn = table.getn
local active = false

D.hooked = setmetatable({}, { __mode = "k" })    -- [frame] = { update, event }
D.byFrame = setmetatable({}, { __mode = "k" })   -- [frame] = record
D.hookCount = 0
D.frameCount = 0
D.stats = { scans = 0, funcScans = 0 }

local capture = nil
local recent = { names = {}, times = {}, head = 0 }
local RECENT = 16
for i = 1, RECENT do recent.names[i] = false; recent.times[i] = 0 end

-- [[ names and owners ]]

local function Owner(value)
  if not Compat.caps.gcTag then return nil end
  local tag = _classicapi_GcTagOf(value)
  if tag and string.sub(tag, 1, 2) == "0x" then return "script" end
  return tag
end
D.Owner = Owner

local function FrameName(frame)
  local name = nil
  if frame.GetDebugName then name = frame:GetDebugName() end
  if not name or name == "" then name = frame.GetName and frame:GetName() end
  if not name or name == "" then
    name = "<" .. (frame.GetObjectType and frame:GetObjectType() or "Frame") .. ">"
  end
  return name
end
D.FrameName = FrameName

local function OwnerOfFrame(frame)
  local fn = frame:GetScript("OnUpdate") or frame:GetScript("OnEvent")
  if fn then return Owner(fn) end
  return Owner(frame)
end

-- [[ events ]]

function D.RecentEvents()
  -- distinct event names seen in the last 16, newest first, with counts
  local out, seen = {}, {}
  for i = 0, RECENT - 1 do
    local idx = recent.head - i
    if idx < 1 then idx = idx + RECENT end
    local n = recent.names[idx]
    if n then
      if seen[n] then seen[n].count = seen[n].count + 1
      else
        seen[n] = { name = n, count = 1 }
        out[getn(out) + 1] = seen[n]
      end
    end
  end
  if getn(out) == 0 then return nil end
  return out
end

local function EventRecord(name)
  local s = E.Core and E.Core.session
  if not s then return nil end
  local rec = s.events[name]
  if not rec then
    rec = { name = name, fires = 0, dispatches = 0, cpu = 0, alloc = 0, listeners = 0,
            fireRate = 0, cpuRate = 0, allocRate = 0 }
    s.events[name] = rec
  end
  return rec
end

local function EnsureCapture()
  if capture then return end
  capture = CreateFrame("Frame", "EqDebugEventCapture")
  capture:SetScript("OnEvent", function()
    if not active then return end
    local ev = event
    local rec = EventRecord(ev)
    if rec then rec.fires = rec.fires + 1 end
    local h = recent.head + 1
    if h > RECENT then h = 1 end
    recent.head = h
    recent.names[h] = ev
  end)
end

-- [[ script hooks: allocation and per-event CPU ]]

local depth = 0
local memAt, gcAt, fnAt, cpuAt, eventAt = {}, {}, {}, {}, {}

local function Enter(fn, ev)
  depth = depth + 1
  memAt[depth], gcAt[depth] = gcinfo()
  fnAt[depth], eventAt[depth] = fn, ev
  if fn and Compat.caps.cpuTimes then cpuAt[depth] = GetFunctionCPUUsage(fn, true) end
end

-- KB allocated since the matching Enter (nil when a collection ran inside),
-- CPU ms of the handler, and the event
local function Leave()
  local d = depth
  if d == 0 then return nil end
  depth = d - 1
  local mem, thr = gcinfo()
  local alloc = nil
  if thr == gcAt[d] then
    alloc = mem - memAt[d]
    if alloc < 0 then alloc = 0 end
  end
  local fn, cpu = fnAt[d], nil
  if fn and Compat.caps.cpuTimes then
    cpu = GetFunctionCPUUsage(fn, true) - cpuAt[d]
    if cpu < 0 then cpu = 0 end
  end
  fnAt[d] = nil
  return alloc, cpu, eventAt[d]
end

local function LeaveEvent(rec)
  local alloc, cpu, name = Leave()
  if not name then return end
  local ev = EventRecord(name)
  if not ev then return end
  local fe = rec.events[name]
  if not fe then
    fe = { count = 0, cpu = 0, alloc = 0 }
    rec.events[name] = fe
  end
  fe.count = fe.count + 1
  ev.dispatches = ev.dispatches + 1
  if alloc then
    rec.alloc = rec.alloc + alloc
    fe.alloc = fe.alloc + alloc
    ev.alloc = ev.alloc + alloc
  end
  if cpu then
    fe.cpu = fe.cpu + cpu
    ev.cpu = ev.cpu + cpu
  end
end

local function FrameRecord(frame)
  local rec = D.byFrame[frame]
  if rec then return rec end
  rec = { name = FrameName(frame), owner = OwnerOfFrame(frame), cpu = 0, calls = 0, alloc = 0,
          cpuRate = 0, callRate = 0, allocRate = 0, events = {}, lastCpu = nil, lastCalls = nil, lastAlloc = 0 }
  D.byFrame[frame] = rec
  return rec
end

local function Hook(frame, rec)
  local h = D.hooked[frame]
  if not h then
    h = { update = false, event = false }
    D.hooked[frame] = h
  end
  local PRE, POST = LE_SCRIPT_BINDING_TYPE_INTRINSIC_PRECALL, LE_SCRIPT_BINDING_TYPE_INTRINSIC_POSTCALL
  if not h.update and frame:GetScript("OnUpdate") then
    h.update = true
    D.hookCount = D.hookCount + 1
    frame:HookScript("OnUpdate", function()
      if not active then return end
      Enter(nil, nil)
    end, PRE)
    frame:HookScript("OnUpdate", function()
      if not active or depth == 0 then return end
      local alloc = Leave()
      if alloc then rec.alloc = rec.alloc + alloc end
    end, POST)
  end
  if not h.event and frame:GetScript("OnEvent") then
    h.event = true
    D.hookCount = D.hookCount + 1
    frame:HookScript("OnEvent", function()
      if not active then return end
      Enter(frame:GetScript("OnEvent"), event)
    end, PRE)
    frame:HookScript("OnEvent", function()
      if not active or depth == 0 then return end
      LeaveEvent(rec)
    end, POST)
  end
end

-- [[ control ]]

function D.Apply(on)
  if on and not Compat.caps.classicapi then on = false end
  active = on
  if on then
    EnsureCapture()
    if capture.RegisterAllEvents then capture:RegisterAllEvents() end
  elseif capture then
    capture:UnregisterAllEvents()
  end
  depth = 0
end

function D.Active() return active end

function D.Reset()
  depth = 0
  for k in pairs(D.byFrame) do D.byFrame[k] = nil end
  for i = 1, RECENT do recent.names[i] = false end
end

-- [[ sampling ]]

local function Delta(now, last)
  if not last or now < last then return now end
  return now - last
end

function D.ScanFrames(s, dt)
  local c = Compat.caps
  if not c.enumFrames then return end
  local profiling = c.frameCpu and c.scriptProfile
  local canHook = c.hookScript and c.gcinfo
  local count = 0
  local frame = EnumerateFrames()
  while frame do
    count = count + 1
    local rec = D.byFrame[frame]
    if profiling then
      local cpu, calls = GetFrameCPUUsage(frame, false)
      if calls > 0 and not rec then rec = FrameRecord(frame) end
      if rec then
        rec.cpuRate = Delta(cpu, rec.lastCpu) / dt
        rec.callRate = Delta(calls, rec.lastCalls) / dt
        rec.cpu, rec.calls = cpu, calls
        rec.lastCpu, rec.lastCalls = cpu, calls
      end
    end
    if canHook then
      local h = D.hooked[frame]
      if not (h and h.update and h.event) then
        if frame:GetScript("OnUpdate") or frame:GetScript("OnEvent") then
          rec = rec or FrameRecord(frame)
          if rec.owner ~= "EqDebug" then Hook(frame, rec) end
        end
      end
    end
    frame = EnumerateFrames(frame)
  end
  D.frameCount = count

  -- publish into the session, bounded
  local list = s.frames
  for frameObj, rec in pairs(D.byFrame) do
    rec.allocRate = Delta(rec.alloc, rec.lastAlloc) / dt
    rec.lastAlloc = rec.alloc
    if rec.cpu > 0 or rec.alloc > 0 then
      local key = rec.name .. "|" .. (rec.owner or "FrameXML")
      list[key] = rec
    end
  end
  local n = U.count(list)
  if n > 400 then
    local arr = {}
    for k, v in pairs(list) do arr[getn(arr) + 1] = { k = k, w = v.cpu + v.alloc / 100 } end
    table.sort(arr, function(a, b) return a.w < b.w end)
    for i = 1, n - 400 do list[arr[i].k] = nil end
  end
end

function D.UpdateEvents(s, dt)
  for name, ev in pairs(s.events) do
    ev.fireRate = Delta(ev.fires, ev.lastFires) / dt
    ev.cpuRate = Delta(ev.cpu, ev.lastCpu) / dt
    ev.allocRate = Delta(ev.alloc, ev.lastAlloc) / dt
    ev.lastFires, ev.lastCpu, ev.lastAlloc = ev.fires, ev.cpu, ev.alloc
    if Compat.caps.registeredFrames then
      local n = 0
      local list = { GetFramesRegisteredForEvent(name) }
      for i = 1, getn(list) do if list[i] ~= capture then n = n + 1 end end
      ev.listeners = n
    end
  end
end

local NAMESPACES = { string = true, table = true, math = true, coroutine = true }

function D.ScanFunctions(s, dt)
  local c = Compat.caps
  if not (c.functionCpu and c.scriptProfile) then return end
  local list = s.funcs
  local function Add(name, fn)
    local owner = Owner(fn)
    if owner == "EqDebug" then return end
    local incl, calls = GetFunctionCPUUsage(fn, true)
    if calls and calls > 0 then
      local excl = GetFunctionCPUUsage(fn, false)
      local rec = list[name]
      if not rec then
        rec = { name = name, owner = owner or "FrameXML", cpu = 0, incl = 0, calls = 0, cpuRate = 0, callRate = 0 }
        list[name] = rec
      end
      rec.cpuRate = Delta(excl, rec.lastCpu) / dt
      rec.callRate = Delta(calls, rec.lastCalls) / dt
      rec.lastCpu, rec.lastCalls = excl, calls
      rec.cpu, rec.incl, rec.calls = excl, incl, calls
    end
  end
  for name, value in pairs(getfenv(0)) do
    if type(name) == "string" then
      local t = type(value)
      if t == "function" then
        Add(name, value)
      elseif t == "table" and (NAMESPACES[name] or string.find(name, "^C_")) then
        for key, fn in pairs(value) do
          if type(key) == "string" and type(fn) == "function" then Add(name .. "." .. key, fn) end
        end
      end
    end
  end
  local n = U.count(list)
  if n > 400 then
    local arr = {}
    for k, v in pairs(list) do arr[getn(arr) + 1] = { k = k, w = v.cpu } end
    table.sort(arr, function(a, b) return a.w < b.w end)
    for i = 1, n - 400 do list[arr[i].k] = nil end
  end
end

local nextFrameScan, nextFuncScan = 0, 0
function D.Second(s, dt, now)
  if not active then return end
  if now >= nextFrameScan then
    nextFrameScan = now + 5
    local ok = pcall(D.ScanFrames, s, 5)
    D.UpdateEvents(s, 5)
    D.stats.scans = D.stats.scans + 1
    if ok then s.coverage.deep = true end
  end
  if now >= nextFuncScan then
    nextFuncScan = now + 10
    pcall(D.ScanFunctions, s, 10)
    D.stats.funcScans = D.stats.funcScans + 1
  end
end

-- /fstack: owner, CPU and allocation of the highlighted frame
function D.AnnotateTooltip(tooltip)
  local region = GetMouseFocus and GetMouseFocus()
  if not region then return end
  tooltip:AddLine(" ")
  tooltip:AddLine("EqDebug")
  tooltip:AddDoubleLine("Owner", Owner(region) or "FrameXML")
  local rec = D.byFrame[region]
  if rec then
    tooltip:AddDoubleLine("CPU", U.ms(rec.cpu))
    tooltip:AddDoubleLine("Allocated", U.kb(rec.alloc))
  end
end

-- [[ inspection (kept from pfDebug's analyzer: look at one frame or global) ]]

local highlight = nil

local function Say(text)
  if E.Core and E.Core.Print then E.Core.Print(text) end
end

-- draw a gold outline around a frame for a few seconds
function D.Highlight(frame)
  if not frame or not frame.GetLeft or not frame:GetLeft() then return false end
  if not highlight then
    highlight = CreateFrame("Frame", "EqDebugHighlight", UIParent)
    highlight:SetFrameStrata("TOOLTIP")
    highlight:SetBackdrop({ edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 2 })
    highlight:SetBackdropBorderColor(0.83, 0.71, 0.24, 1)
    highlight:Hide()
  end
  highlight:ClearAllPoints()
  highlight:SetAllPoints(frame)
  highlight.left = 4
  highlight:SetScript("OnUpdate", function()
    highlight.left = highlight.left - arg1
    if highlight.left <= 0 then
      highlight:Hide()
      highlight:SetScript("OnUpdate", nil)
    end
  end)
  highlight:Show()
  return true
end

-- /eqd inspect <FrameName>
function D.Inspect(name)
  local frame = type(name) == "string" and getglobal(name) or name
  if type(frame) ~= "table" or not frame.GetObjectType then
    Say("No frame named '" .. tostring(name) .. "'.")
    return false
  end
  local lines = { "Frame " .. FrameName(frame) .. "  type " .. frame:GetObjectType() }
  if frame.GetParent and frame:GetParent() then lines[getn(lines) + 1] = "parent " .. FrameName(frame:GetParent()) end
  lines[getn(lines) + 1] = "owner " .. (Owner(frame) or (Compat.caps.gcTag and "FrameXML" or "unknown (needs ClassicAPI)"))
  for _, script in ipairs({ "OnUpdate", "OnEvent" }) do
    local fn = frame.GetScript and frame:GetScript(script)
    if fn then
      local text = script .. " owner " .. (Owner(fn) or "FrameXML")
      if Compat.caps.functionCpu and Compat.caps.scriptProfile then
        local ms, calls = GetFunctionCPUUsage(fn, true)
        text = text .. "  " .. U.ms(ms) .. " in " .. calls .. " calls"
      end
      lines[getn(lines) + 1] = text
    end
  end
  if Compat.caps.frameCpu and Compat.caps.scriptProfile then
    local ms, calls = GetFrameCPUUsage(frame, false)
    lines[getn(lines) + 1] = "all scripts " .. U.ms(ms) .. " in " .. calls .. " calls"
  end
  local rec = D.byFrame[frame]
  if rec then lines[getn(lines) + 1] = "allocated " .. U.kb(rec.alloc) end
  for i = 1, getn(lines) do Say(lines[i]) end
  D.Highlight(frame)
  return true
end

-- /eqd global <Name>: owner and cost of one global
function D.InspectGlobal(name)
  local v = getglobal(name)
  if v == nil then Say("No global named '" .. tostring(name) .. "'."); return false end
  local text = name .. "  " .. type(v)
  if type(v) == "function" or type(v) == "table" then text = text .. "  owner " .. (Owner(v) or (Compat.caps.gcTag and "FrameXML" or "unknown")) end
  if type(v) == "function" and Compat.caps.functionCpu and Compat.caps.scriptProfile then
    local excl, calls = GetFunctionCPUUsage(v, false)
    local incl = GetFunctionCPUUsage(v, true)
    text = text .. "  " .. U.ms(excl) .. " own, " .. U.ms(incl) .. " with callees, " .. calls .. " calls"
  end
  Say(text)
  return true
end

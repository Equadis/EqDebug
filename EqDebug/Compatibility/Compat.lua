-- EqDebug: client compatibility layer.
--
-- Everything in EqDebug is written in the dialect of the Vanilla 1.12 client
-- (Lua 5.0): no `...` expression, no `#`, no `%` operator, no string.match or
-- string.gmatch, no select(). Run Scripts/lint_lua50.py after any edit: the test
-- suite runs on LuaJIT, which accepts all of those and would not tell you.
--
-- This file creates the addon namespace and detects what the client can do.
-- Nothing else in EqDebug tests for ClassicAPI by name: it asks Compat.caps.

EqDebug = EqDebug or {}
local E = EqDebug

E.VERSION = "1.0.0"
E.SCHEMA = 1            -- SavedVariables / report schema
E.NAME = "EqDebug"

local Compat = {}
E.Compat = Compat

-- Capabilities, set by Compat.Detect(). A missing capability is false, never
-- a guess: the interface shows such a metric as unavailable.
Compat.caps = {}

local function IsFn(name)
  return type(getglobal(name)) == "function"
end

function Compat.Detect()
  local c = {}
  c.gcinfo = type(gcinfo) == "function"
  c.timer = type(debugprofilestop) == "function"
  c.netStats = type(GetNetStats) == "function"
  c.framerate = type(GetFramerate) == "function"
  c.debugstack = type(debugstack) == "function"
  c.errorHandler = type(seterrorhandler) == "function" and type(geterrorhandler) == "function"

  -- ClassicAPI: a table or one of the functions it adds. Both are tested so a
  -- renamed table does not hide the functions.
  c.classicapi = (type(ClassicAPI) == "table") or IsFn("GetFrameCPUUsage")
  c.addonMemory = IsFn("UpdateAddOnMemoryUsage") and IsFn("GetAddOnMemoryUsage")
  c.addonCpuApi = IsFn("UpdateAddOnCPUUsage") and IsFn("GetAddOnCPUUsage")
  c.frameCpu = IsFn("GetFrameCPUUsage")
  c.functionCpu = IsFn("GetFunctionCPUUsage")
  c.eventCpu = IsFn("GetEventCPUUsage")
  c.scriptCpu = IsFn("GetScriptCPUUsage")
  c.resetCpu = IsFn("ResetCPUUsage")
  c.enumFrames = IsFn("EnumerateFrames")
  c.hookScript = (LE_SCRIPT_BINDING_TYPE_INTRINSIC_PRECALL ~= nil) and (LE_SCRIPT_BINDING_TYPE_INTRINSIC_POSTCALL ~= nil)
  c.gcTag = IsFn("_classicapi_GcTagOf")
  c.registeredFrames = IsFn("GetFramesRegisteredForEvent")
  c.addonProfiler = (type(C_AddOnProfiler) == "table") and (type(C_AddOnProfiler.GetAddOnMetric) == "function")

  -- scriptProfile is read by the game once, when the UI loads. SetCVar changes
  -- what GetCVar returns at once but not what the profiler does, so the value is
  -- captured on the first detection after load and never re-read.
  if Compat.scriptProfileAtLoad == nil then
    Compat.scriptProfileAtLoad = false
    if type(GetCVar) == "function" then
      local v = GetCVar("scriptProfile")
      Compat.scriptProfileAtLoad = (v == "1" or v == 1)
    end
  end
  c.scriptProfile = Compat.scriptProfileAtLoad
  c.cpuTimes = c.addonCpuApi and c.scriptProfile

  Compat.caps = c
  return c
end

-- Feature list shown by /eqd status and written to the report, so a reader
-- knows which numbers could not exist on this client.
Compat.CAP_NOTES = {
  { "gcinfo",       "Total Lua memory and garbage collection detection" },
  { "timer",        "High resolution timer for EqDebug's own overhead" },
  { "netStats",     "Latency and bandwidth (GetNetStats)" },
  { "addonMemory",  "Per-addon memory (needs ClassicAPI)" },
  { "addonCpuApi",  "Per-addon CPU API (needs ClassicAPI)" },
  { "scriptProfile","CPU profiling enabled (scriptProfile=1, set at UI load)" },
  { "addonProfiler","Always-on per-tick addon timings (C_AddOnProfiler)" },
  { "frameCpu",     "Per-frame CPU (needs ClassicAPI and scriptProfile)" },
  { "functionCpu",  "Per-function CPU (needs ClassicAPI and scriptProfile)" },
  { "eventCpu",     "Event CPU totals (needs ClassicAPI and scriptProfile)" },
  { "enumFrames",   "Frame enumeration (needs ClassicAPI)" },
  { "hookScript",   "Allocation per script via intrinsic hooks (needs ClassicAPI)" },
  { "gcTag",        "Ownership of tables, functions and frames (needs ClassicAPI)" },
  { "errorHandler", "Lua error capture" },
}

-- [[ small portable helpers used everywhere ]]

function Compat.Now()
  return GetTime()
end

function Compat.WallClock()
  if type(time) == "function" then return time() end
  return 0
end

function Compat.Date(fmt, t)
  if type(date) ~= "function" then return "" end
  if t then return date(fmt, t) end
  return date(fmt)
end

-- Safe call: returns ok, a, b, c. Used around client APIs that may raise.
function Compat.Try(fn, a1, a2, a3)
  local ok, r1, r2, r3 = pcall(fn, a1, a2, a3)
  if ok then return true, r1, r2, r3 end
  return false
end

-- /fstack annotation (ClassicAPI_DebugTools): owner, CPU and allocation of the
-- highlighted frame. Method from brues-code/pfDebug fstack.lua (MIT).
local function AnnotateFrameStack()
  if not (FrameStackTooltip and FrameStackTooltip.HookScript) then return end
  if Compat.fstackHooked then return end
  Compat.fstackHooked = true
  FrameStackTooltip:HookScript("OnTooltipSetFrameStack", function()
    local P = E.Deep
    if not P or not P.AnnotateTooltip then return end
    P.AnnotateTooltip(FrameStackTooltip)
  end)
end

function Compat.InstallFrameStack()
  if IsAddOnLoaded and IsAddOnLoaded("ClassicAPI_DebugTools") then
    AnnotateFrameStack()
  end
end

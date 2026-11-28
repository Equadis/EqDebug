-- EqDebug: bootstrap, recording control and slash commands.
--
-- The one place that connects the profiler (measurement), the model (analysis),
-- the store (persistence) and the interface (presentation). Each of those talks
-- to the others only through the functions here and the session table.

local E = EqDebug
local U = E.Util
local Compat = E.Compat
local Session = E.Session
local P = E.Profiler
local Core = {}
E.Core = Core

local getn = table.getn

Core.session = nil
Core.model = nil
Core.modelAt = -100
Core.modelDirty = true
Core.ready = false

local function Print(msg)
  if DEFAULT_CHAT_FRAME then
    DEFAULT_CHAT_FRAME:AddMessage("|cff4ea1ffEqDebug|r: " .. msg)
  end
end
Core.Print = Print

-- [[ confirmation popup ]]

local pendingAccept = nil
function Core.Confirm(text, onAccept)
  pendingAccept = onAccept
  if StaticPopupDialogs and StaticPopup_Show then
    StaticPopupDialogs["EQDEBUG_CONFIRM"] = StaticPopupDialogs["EQDEBUG_CONFIRM"] or {
      text = "%s", button1 = TEXT(ACCEPT), button2 = TEXT(CANCEL), timeout = 0, whileDead = 1, hideOnEscape = 1,
      OnAccept = function()
        local fn = pendingAccept
        pendingAccept = nil
        if fn then fn() end
      end,
      OnCancel = function() pendingAccept = nil end,
    }
    StaticPopup_Show("EQDEBUG_CONFIRM", text)
  else
    -- no popup system (tests): accept
    if onAccept then onAccept() end
  end
end

-- [[ settings ]]

function Core.Settings()
  return E.db and E.db.settings
end

-- [[ model: analysed lazily and cached ]]

function Core.GetModel(force, maxAge)
  local s = Core.session
  if not s then return nil end
  local now = GetTime()
  if force or Core.modelDirty or not Core.model or Core.modelSession ~= s or (now - Core.modelAt) > (maxAge or 5) then
    Core.model = E.Model.Analyze(s)
    Core.modelAt = now
    Core.modelSession = s
    Core.modelDirty = false
  end
  return Core.model
end

function Core.InvalidateModel() Core.modelDirty = true end

-- [[ recording control ]]

local function NewSession()
  local st = Core.Settings()
  local s = Session.new(st, Compat.WallClock(), P.mode)
  Core.session = s
  Core.InvalidateModel()
  return s
end

function Core.Record()
  if P.state == "paused" then return Core.Resume() end
  if P.state == "recording" then return false end
  local s = Core.session
  if not s or s.meta.state == "stopped" then s = NewSession() end
  P.Start(s)
  Core.RefreshUI()
  return true
end

function Core.Pause()
  local ok = P.Pause()
  Core.RefreshUI()
  return ok
end

function Core.Resume()
  local ok = P.Resume()
  Core.RefreshUI()
  return ok
end

-- Save the current session into SavedVariables (written at /reload or logout).
function Core.Save(silent)
  local s = Core.session
  if not s or not E.db then return false end
  if (s.meta.duration or 0) < 10 and s.series:count() < 5 then
    if not silent then Print("Nothing to save yet: the recording is too short.") end
    return false
  end
  local m = Core.GetModel(true)
  E.Store.Save(E.db, s, E.db.settings.retention, E.Report.Diag(s, m))
  if not silent then Print("Session saved: " .. s.meta.name .. ". It reaches disk when you /reload or log out.") end
  return true
end

function Core.Stop()
  if P.state == "idle" then return false end
  P.Stop()
  Core.InvalidateModel()
  Core.Save(true)
  Core.RefreshUI()
  return true
end

function Core.Reset()
  P.Reset()
  Core.InvalidateModel()
  Core.RefreshUI()
  Print("Statistics reset.")
end

-- one manual collection, marked on the timeline
function Core.CollectNow()
  if P.state == "idle" then
    Print("Start a recording first so the collection is measured.")
    return
  end
  local ok, freed = P.CollectNow()
  if ok then Print("Collected " .. U.kb(freed) .. ". Marked on the timeline.") end
  Core.RefreshUI()
end

-- [[ modes ]]

function Core.SetMode(mode)
  local ok, st = P.SetMode(mode)
  if not ok then
    Print("Mode '" .. mode .. "' is not available: " .. tostring(st))
    return false
  end
  local s = Core.Settings()
  if s then s.mode = mode end
  if type(st) == "table" and st.needsReload and not Compat.caps.scriptProfile then
    Core.Confirm("EqDebug needs CPU profiling (scriptProfile) for exact CPU times. Enable it and reload the UI now?\n\nProfiling makes every Lua call slightly slower; turn it off when you finish.", function()
      SetCVar("scriptProfile", "1")
      ReloadUI()
    end)
  end
  Core.InvalidateModel()
  Core.RefreshUI()
  return true
end

-- Fully back to the lightweight state: monitor mode, no deep work, scriptProfile off.
function Core.ProfilingOff()
  P.SetMode("monitor")
  local s = Core.Settings()
  if s then s.mode = "monitor" end
  local needs = Compat.caps.scriptProfile or (E.Deep and E.Deep.hookCount > 0)
  if needs then
    Core.Confirm("Profiling is now off in EqDebug. To remove the CPU profiler's own cost and the script hooks, reload the UI. Reload now?", function()
      SetCVar("scriptProfile", "0")
      ReloadUI()
    end)
  else
    Print("Profiling is off. Monitor mode is active.")
  end
  Core.RefreshUI()
end

function Core.ProfilingOn()
  local ok = Core.SetMode("profile")
  if ok then
    local st = P.ModeStatus("profile")
    for i = 1, getn(st.notes) do Print(st.notes[i]) end
  end
end

-- [[ errors and the once-a-second hook ]]

function Core.OnLuaError(msg, stack)
  local s = Core.session
  if not s or P.state ~= "recording" then return end
  local now = P.SessionTime()
  local cur = s.spikes.current and (getn(s.spikes.list) + 1) or (getn(s.spikes.list) > 0 and getn(s.spikes.list) or nil)
  local e = s.errors:record(msg, stack, now, Compat.WallClock(), cur)
  P.NoteError()
  if e and e.addon then
    local a = s.addons[e.addon]
    if a then a.errors = (a.errors or 0) + 1 end
  end
end

function Core.OnSecond(s, now)
  if E.UI and E.UI.OnSecond then E.UI.OnSecond(s, now) end
end

function Core.RefreshUI()
  if E.UI and E.UI.Refresh then E.UI.Refresh() end
end

-- [[ export ]]

function Core.PrepareReport()
  local s = Core.session
  if not s or (s.series:count() < 5) then
    Print("Record for at least a few seconds before exporting.")
    return false
  end
  local m = Core.GetModel(true)
  Core.Save(true)
  E.Report.Prepare(E.db, s, m, Compat.WallClock())
  Print("Report prepared (" .. E.db.report.fileName .. ").")
  Print("Reload the UI or log out so the game writes it to disk, then open EqDebug Exporter.")
  Core.Confirm("The report is ready. The game writes it to disk when the UI reloads or you log out. Reload now?\n\nUnsaved recordings are lost if the game crashes before this.", function() ReloadUI() end)
  return true
end

-- [[ status and help ]]

local function Status()
  local c = Compat.caps
  Print("EqDebug " .. E.VERSION .. "  mode " .. P.mode .. "  " .. P.state)
  local names = {}
  for i = 1, getn(Compat.CAP_NOTES) do
    local n = Compat.CAP_NOTES[i]
    names[getn(names) + 1] = (c[n[1]] and "|cff44cc44yes|r " or "|cffcc4444no|r ") .. n[2]
  end
  for i = 1, getn(names) do Print("  " .. names[i]) end
end

local HELP = {
  "/eqd - open or close the window",
  "/eqd record | pause | resume | stop | reset",
  "/eqd mode monitor|profile|deep",
  "/eqd widget - show or hide the widget",
  "/eqd export - prepare a diagnostic report",
  "/eqd troubleshoot - open the troubleshooter",
  "/eqd profile on|off - CPU profiling (asks before reloading)",
  "/eqd gc - one manual garbage collection (marked on the timeline)",
  "/eqd status - what this client supports",
  "/eqd inspect FrameName | /eqd global Name - owner and CPU of one frame or global",
}

function Core.Slash(msg)
  msg = string.lower(U.trim(msg or ""))
  local sp = string.find(msg, " ", 1, true)
  local cmd, arg = msg, ""
  if sp then
    cmd = string.sub(msg, 1, sp - 1)
    arg = U.trim(string.sub(msg, sp + 1))
  end
  if cmd == "" then
    if E.UI then E.UI.Toggle() end
  elseif cmd == "record" then
    if not Core.Record() then Print("Already recording.") end
  elseif cmd == "pause" then
    if not Core.Pause() then Print("Nothing to pause.") end
  elseif cmd == "resume" then
    if not Core.Resume() then Print("Nothing to resume.") end
  elseif cmd == "stop" then
    if not Core.Stop() then Print("Not recording.") end
  elseif cmd == "reset" then
    Core.Reset()
  elseif cmd == "mode" then
    if arg == "" then Print("Mode: " .. P.mode) else Core.SetMode(arg) end
  elseif cmd == "widget" then
    if E.UI then E.UI.ToggleWidget() end
  elseif cmd == "export" then
    Core.PrepareReport()
  elseif cmd == "troubleshoot" or cmd == "troubleshooter" then
    if E.UI then E.UI.ShowTroubleshooter() end
  elseif cmd == "profile" then
    if arg == "on" then Core.ProfilingOn()
    elseif arg == "off" then Core.ProfilingOff()
    else Print("Use /eqd profile on or /eqd profile off.") end
  elseif cmd == "gc" then
    Core.CollectNow()
  elseif cmd == "status" then
    Status()
  elseif cmd == "inspect" then
    if E.Deep and arg ~= "" then E.Deep.Inspect(arg) else Print("Use /eqd inspect FrameName.") end
  elseif cmd == "global" then
    if E.Deep and arg ~= "" then E.Deep.InspectGlobal(arg) else Print("Use /eqd global Name.") end
  else
    for i = 1, getn(HELP) do Print(HELP[i]) end
  end
end

-- [[ load ]]

local boot = nil

function Core.Init()
  if Core.ready then return end
  Compat.Detect()
  EqDebugDB = E.Store.Migrate(EqDebugDB)
  E.db = EqDebugDB
  local st = E.db.settings
  local want = st.mode or "monitor"
  P.mode = "monitor"
  local status = P.ModeStatus(want)
  if status.ok and (want == "monitor" or Compat.caps.cpuTimes or Compat.caps.addonProfiler or Compat.caps.addonMemory) then
    P.mode = want
  end
  Core.session = nil
  Core.ready = true
  Compat.InstallFrameStack()
  if E.UI and E.UI.Init then E.UI.Init() end
  if st.autoStart then Core.Record() end
end

function Core.OnLogout()
  if not Core.ready then return end
  local s = Core.session
  if s and P.state ~= "idle" then
    P.Stop()
  end
  if s then Core.Save(true) end
end

local function OnEvent()
  if event == "ADDON_LOADED" and arg1 == "EqDebug" then
    Core.Init()
  elseif event == "PLAYER_LOGOUT" then
    Core.OnLogout()
  elseif event == "ADDON_LOADED" and Compat.InstallFrameStack then
    Compat.InstallFrameStack()
  end
end

boot = CreateFrame("Frame", "EqDebugBoot")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGOUT")
boot:SetScript("OnEvent", OnEvent)

SLASH_EQDEBUG1 = "/eqdebug"
SLASH_EQDEBUG2 = "/eqd"
SlashCmdList["EQDEBUG"] = function(msg) Core.Slash(msg) end

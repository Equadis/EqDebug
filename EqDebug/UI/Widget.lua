-- EqDebug: the compact widget:  FPS | ms | MB
--
-- Method and shape from pfDebug's widget (brues-code/pfDebug widget.lua, MIT,
-- (c) 2018 Shagu): a small draggable frame with a tooltip. The allocation peak
-- bar was dropped; the interactive graph covers it.
--
-- The widget redraws at most once a second and only when a string changed.
-- While a recording runs, the recorder's own once-a-second step calls Tick, so
-- the widget adds no OnUpdate work of its own then; when idle, a one-second
-- throttled OnUpdate keeps the numbers live.

local E = EqDebug
local T = E.Theme
local W = E.Widgets
local U = E.Util
local P = E.Profiler
local WG = {}
E.WidgetUI = WG

local getn = table.getn

local function Settings()
  return E.Core.Settings().widget
end

function WG.Create()
  local f = CreateFrame("Button", "EqDebugWidget", UIParent)
  f:SetWidth(132)
  f:SetHeight(20)
  f:SetFrameStrata("MEDIUM")
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  T.backdrop(f, T.c.bg, T.c.border)

  f.dot = f:CreateTexture(nil, "OVERLAY")
  f.dot:SetWidth(8)
  f.dot:SetHeight(8)
  f.dot:SetTexture(T.icon("dot"))
  f.dot:SetPoint("LEFT", f, "LEFT", 5, 0)
  f.text = W.text(f, 10, T.c.fg, "LEFT")
  f.text:SetPoint("LEFT", f.dot, "RIGHT", 4, 0)
  f.text:SetPoint("RIGHT", f, "RIGHT", -4, 0)

  local st = Settings()
  f:ClearAllPoints()
  if st.x then
    f:SetPoint(st.point or "TOPLEFT", UIParent, "BOTTOMLEFT", st.x, st.y)
  else
    f:SetPoint("TOP", UIParent, "TOP", 0, -30)
  end

  f.shownText = nil
  f.acc = 0

  f:SetScript("OnDragStart", function()
    if not Settings().locked then f:StartMoving(); f.moving = true end
  end)
  f:SetScript("OnDragStop", function()
    f:StopMovingOrSizing()
    f.moving = false
    local left, top = f:GetLeft(), f:GetTop()
    if left and top then
      local s = Settings()
      s.point, s.x, s.y = "TOPLEFT", left, top
    end
  end)
  f:SetScript("OnClick", function()
    if arg1 == "RightButton" then
      local items = {
        { label = Settings().locked and "Unlock" or "Lock", value = "lock" },
        { label = "Hide widget", value = "hide" },
        { label = "Open EqDebug", value = "open" },
      }
      f.menuDown = true
      W.openMenu(f, items, function(v)
        if v == "lock" then Settings().locked = not Settings().locked
        elseif v == "hide" then Settings().shown = false; f:Apply()
        elseif v == "open" then E.UI.Toggle() end
      end, 110)
    else
      E.UI.Toggle()
    end
  end)

  f:SetScript("OnEnter", function()
    GameTooltip:SetOwner(f, "ANCHOR_BOTTOM")
    WG.FillTooltip(f)
  end)
  f:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- idle refresh: once a second, only while shown and not recording
  f:SetScript("OnUpdate", function()
    if P.state == "recording" then return end
    f.acc = f.acc + arg1
    if f.acc >= 1 then
      f.acc = 0
      f:Tick()
    end
  end)

  f.Tick = function(self) WG.Update(self) end
  f.Apply = function(self)
    local s = Settings()
    if s.shown then self:Show() else self:Hide() end
    self:Tick()
  end
  f:Apply()
  return f
end

local function Values()
  local s = E.Core.session
  local L = s and s.latest or {}
  local fps, frameMs, mem = L.fps, L.frameMs, L.mem
  if P.state ~= "recording" or not fps then
    if E.Compat.caps.framerate then
      fps = GetFramerate()
      frameMs = fps and fps > 0 and (1000 / fps) or nil
    end
    mem = E.Compat.caps.gcinfo and gcinfo() or nil
  end
  return fps, frameMs, mem, L
end

function WG.Update(f)
  if not f:IsShown() then return end
  local fps, ms, mem = Values()
  local text = string.format("%s | %s | %s",
    fps and string.format("%.0f", fps) or "n/a",
    ms and string.format("%.0f", ms) or "n/a",
    mem and string.format("%.1f", mem / 1024) or "n/a")
  if text ~= f.shownText then
    f.shownText = text
    f.text:SetText(text)
    local c = T.c.fg
    if fps then c = fps >= 45 and T.c.fg or (fps >= 25 and T.c.amber or T.c.red) end
    f.text:SetTextColor(c[1], c[2], c[3], 1)
  end
  local s = Settings()
  if s.recording then
    f.dot:Show()
    local c = T.c.disabled
    if P.state == "recording" then c = T.c.red elseif P.state == "paused" then c = T.c.amber end
    f.dot:SetVertexColor(c[1], c[2], c[3])
  else
    f.dot:Hide()
  end
end

-- the three heaviest addons by a value, from the session's addon records
local function Top3(s, valueOf)
  local list = {}
  for _, a in pairs(s.addons) do
    local v = valueOf(a)
    if v and v > 0 and a.name ~= "EqDebug" then list[getn(list) + 1] = { a = a, v = v } end
  end
  table.sort(list, function(x, y) return x.v > y.v end)
  for i = 4, getn(list) do list[i] = nil end
  return list
end

function WG.FillTooltip(f)
  local s = E.Core.session
  local fps, ms, mem, L = Values()
  GameTooltip:SetText("EqDebug", 1, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("FPS", fps and string.format("%.0f", fps) or "n/a", 0.7, 0.75, 0.85, 1, 1, 1)
  GameTooltip:AddDoubleLine("Frame time", ms and U.ms(ms) or "n/a", 0.7, 0.75, 0.85, 1, 1, 1)
  local lat = L.lat
  if P.state ~= "recording" and E.Compat.caps.netStats then local _, _, l = GetNetStats(); lat = l end
  GameTooltip:AddDoubleLine("Latency", lat and (U.ms(lat) .. (L.latAge and ("  (" .. U.duration(L.latAge) .. " old)") or "")) or "n/a", 0.7, 0.75, 0.85, 1, 1, 1)
  GameTooltip:AddDoubleLine("Lua memory", mem and U.kb(mem) or "n/a", 0.7, 0.75, 0.85, 1, 1, 1)
  if not s or P.state == "idle" then
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Not recording. Left-click to open, then press record.", 0.55, 0.6, 0.7, 1)
    GameTooltip:Show()
    return
  end
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine("Top CPU", 0.83, 0.71, 0.24)
  local cpu = Top3(s, function(a) return a.ring:last() end)
  if getn(cpu) == 0 then
    GameTooltip:AddLine(P.mode == "monitor" and "n/a: needs Profile mode" or "n/a: no CPU timing on this client", 0.55, 0.6, 0.7)
  end
  for i = 1, getn(cpu) do GameTooltip:AddDoubleLine(cpu[i].a.title or cpu[i].a.name, U.ms(cpu[i].v) .. "/s", 1, 1, 1, 1, 1, 1) end
  GameTooltip:AddLine("Top allocation", 0.83, 0.71, 0.24)
  local al = Top3(s, function(a) return a.allocSecs > 0 and (a.allocKB / a.allocSecs) or nil end)
  if getn(al) == 0 then
    GameTooltip:AddLine("n/a: needs Profile mode and per-addon memory", 0.55, 0.6, 0.7)
  end
  for i = 1, getn(al) do GameTooltip:AddDoubleLine(al[i].a.title or al[i].a.name, U.kbRate(al[i].v), 1, 1, 1, 1, 1, 1) end
  local n = getn(s.spikes.list)
  GameTooltip:AddLine("Recent incidents", 0.83, 0.71, 0.24)
  if n == 0 then GameTooltip:AddLine("None", 0.55, 0.6, 0.7) end
  for i = n, math.max(1, n - 2), -1 do
    local inc = s.spikes.list[i]
    local c = T.severity(inc.sev >= 3 and 2 or 1)
    GameTooltip:AddDoubleLine(U.clock(inc.t) .. "  " .. E.Spikes.SEVERITY[inc.sev], U.ms(inc.peak), c[1], c[2], c[3], 1, 1, 1)
  end
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine("Click: open  Right-click: lock or hide  Drag: move", 0.5, 0.55, 0.65)
  GameTooltip:Show()
end

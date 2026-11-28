-- EqDebug: the main window.
--
--   header      title, recording indicator, mode, settings, close
--   live stats  FPS, latency, memory, spikes
--   graph       timeline with incident markers
--   filters     search, category, severity, sort, more
--   results     source, issue, impact, trend; click a row to expand it
--   toolbar     record, pause, stop, reset, troubleshoot, history, export
--
-- The window is built the first time it opens. It reads the shared model through
-- Core.GetModel and draws it; it holds no analysis of its own.

local E = EqDebug
local T = E.Theme
local W = E.Widgets
local VM = E.ViewModel
local U = E.Util
local P = E.Profiler
local UI = {}
E.UI = UI

local getn = table.getn

UI.filter = VM.defaultFilter()
UI.expanded = {}
UI.selected = nil          -- selected incident index
UI.viewed = nil            -- a saved session being viewed instead of the live one
UI.viewedModel = nil
UI.panel = nil
UI.troubleshoot = false
UI.profileOpen = {}
UI.lines = {}
UI.rows = {}

local WIN = "EqDebugWindow"

-- [[ small helpers ]]

local function Session()
  return UI.viewed or E.Core.session
end

local function Model()
  if UI.viewed then
    if not UI.viewedModel then UI.viewedModel = E.Model.Analyze(UI.viewed) end
    return UI.viewedModel
  end
  return E.Core.GetModel()
end

local function Wide() return UI.win and UI.win:GetWidth() or 640 end

local function Label(name, list)
  for i = 1, getn(list) do if list[i][1] == name then return list[i][2] end end
  return tostring(name)
end

local function Trend(r)
  if r.trend == nil then return "-", T.c.dim end
  local pct = r.trend * 100
  if pct > 999 then pct = 999 elseif pct < -999 then pct = -999 end
  local c = T.c.dim
  if r.category == "fpsloss" then
    if pct > 25 then c = T.c.amber elseif pct < -25 then c = T.c.green end
  end
  return string.format("%+.0f%%", pct), c
end

-- [[ live values: the recorder's second, or direct readings when idle ]]

local function LiveValues()
  local s = E.Core.session
  local L = s and s.latest or {}
  local fps, lat, mem = L.fps, L.lat, L.mem
  local latAge = L.latAge
  if P.state == "idle" or not fps then
    if E.Compat.caps.framerate then fps = GetFramerate() end
    if E.Compat.caps.netStats then
      local _, _, l = GetNetStats()
      lat, latAge = l, nil
    end
    if E.Compat.caps.gcinfo then mem = gcinfo() end
  end
  return fps, lat, latAge, mem
end

-- [[ window construction ]]

local function SavePosition()
  local w = UI.win
  local st = E.Core.Settings()
  if not st or not w then return end
  local left, top = w:GetLeft(), w:GetTop()
  if left and top then
    st.window.point = "TOPLEFT"
    st.window.x, st.window.y = left, top
  end
  st.window.w, st.window.h = w:GetWidth(), w:GetHeight()
end

local function Cell(parent, label, width)
  local f = CreateFrame("Frame", nil, parent)
  f:SetHeight(34)
  T.backdrop(f, T.c.panel, T.c.border)
  f.title = W.text(f, 9, T.c.dim, "LEFT")
  f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -4)
  f.title:SetText(label)
  f:EnableMouse(true)
  f.value = W.text(f, 14, T.c.fg, "LEFT")
  f.value:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 6, 4)
  f.note = W.text(f, 9, T.c.dim, "RIGHT")
  f.note:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 5)
  return f
end

local function BuildHeader(win)
  local h = CreateFrame("Frame", nil, win)
  h:SetHeight(24)
  h:SetPoint("TOPLEFT", win, "TOPLEFT", 6, -6)
  h:SetPoint("TOPRIGHT", win, "TOPRIGHT", -6, -6)
  h:EnableMouse(true)
  h:SetScript("OnMouseDown", function() if arg1 == "LeftButton" then win:StartMoving() end end)
  h:SetScript("OnMouseUp", function() win:StopMovingOrSizing(); SavePosition() end)

  h.title = W.text(h, 13, T.c.fg, "LEFT")
  h.title:SetPoint("LEFT", h, "LEFT", 2, 0)
  h.title:SetText("Eq|cff4ea1ffDebug|r")

  h.close = W.iconButton(h, "close", "Close", function() win:Hide() end)
  h.close:SetPoint("RIGHT", h, "RIGHT", 0, 0)
  h.settings = W.iconButton(h, "settings", "Settings", function() UI.TogglePanel("settings") end)
  h.settings:SetPoint("RIGHT", h.close, "LEFT", -4, 0)

  h.mode = W.textButton(h, "Monitor", function()
    local info = T.MODE_INFO[P.mode]
    return "Recording mode: " .. info.name, info.text, "Click to change."
  end, function(b) UI.ModeMenu(b) end, 74)
  h.mode:SetPoint("RIGHT", h.settings, "LEFT", -8, 0)

  h.dot = h:CreateTexture(nil, "OVERLAY")
  h.dot:SetWidth(8)
  h.dot:SetHeight(8)
  h.dot:SetTexture(T.icon("dot"))
  h.dot:SetPoint("LEFT", h.title, "RIGHT", 12, 0)
  h.state = W.text(h, 10, T.c.dim, "LEFT")
  h.state:SetPoint("LEFT", h.dot, "RIGHT", 4, 0)
  return h
end

local function BuildStats(win, anchor)
  local row = CreateFrame("Frame", nil, win)
  row:SetHeight(34)
  row:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
  row:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -4)
  row.cells = {}
  local names = { "FPS", "LATENCY", "MEMORY", "SPIKES" }
  for i = 1, 4 do
    local c = Cell(row, names[i])
    row.cells[i] = c
  end
  local function Place()
    local w = row:GetWidth()
    if not w or w < 40 then return end
    local cw = (w - 12) / 4
    for i = 1, 4 do
      local c = row.cells[i]
      c:ClearAllPoints()
      c:SetPoint("TOPLEFT", row, "TOPLEFT", (i - 1) * (cw + 4), 0)
      c:SetWidth(cw)
    end
  end
  row:SetScript("OnSizeChanged", Place)
  row.Place = Place
  W.tip(row.cells[1], function() return "Frames per second", "Average over the last second. Lower bound of the second shown at the right." end)
  W.tip(row.cells[2], function() return "Latency", "The client refreshes this rarely; the age of the reading is shown at the right." end)
  W.tip(row.cells[3], function() return "Lua memory", "Total memory used by the game's Lua state, all addons together." end)
  W.tip(row.cells[4], function() return "Frame-time spikes", "Incidents in this recording. Colour is the most severe." end)
  return row
end

local function BuildFilters(win, anchor)
  local f = CreateFrame("Frame", nil, win)
  f:SetHeight(20)
  f:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
  f:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -6)

  f.search = W.editBox(f, 150, "Search", function(text)
    UI.filter.text = text
    UI.ApplyFilter()
  end)
  f.search:SetPoint("LEFT", f, "LEFT", 0, 0)
  W.tip(f.search, "Search source and issue. Also: addon:name  sev:red  cat:leaks")

  f.cat = W.textButton(f, "All", "Category", function(b)
    local items = {}
    for i = 1, getn(E.Model.CATEGORIES) do
      local c = E.Model.CATEGORIES[i]
      items[i] = { label = c[2], value = c[1], checked = UI.filter.category == c[1] }
    end
    W.openMenu(b, items, function(v) UI.filter.category = v; UI.ApplyFilter() end, 150)
    b.menuDown = true
  end, 110)
  f.cat.menuDown = true
  f.cat:SetPoint("LEFT", f.search, "RIGHT", 4, 0)

  f.sev = W.textButton(f, "Any severity", "Severity", function(b)
    local items = {}
    for i = 1, getn(VM.SEVERITIES) do
      local c = VM.SEVERITIES[i]
      items[i] = { label = c[2], value = c[1], checked = UI.filter.minSeverity == c[1] }
    end
    W.openMenu(b, items, function(v) UI.filter.minSeverity = v; UI.ApplyFilter() end, 150)
  end, 110)
  f.sev.menuDown = true
  f.sev:SetPoint("LEFT", f.cat, "RIGHT", 4, 0)

  f.sort = W.textButton(f, "Sort", "Sort by. Click a column header to sort by it.", function(b)
    local items = {}
    for i = 1, getn(VM.SORTS) do
      local c = VM.SORTS[i]
      items[i] = { label = c[2], value = c[1], checked = UI.filter.sort == c[1] }
    end
    W.openMenu(b, items, function(v)
      UI.filter.sort = v
      UI.filter.desc = not (v == "source" or v == "issue")
      UI.ApplyFilter()
    end, 160)
  end, 120)
  f.sort.menuDown = true
  f.sort:SetPoint("LEFT", f.sev, "RIGHT", 4, 0)

  f.more = W.iconButton(f, "filter", "More filters: combat, source type, period, addon", function() UI.ToggleMore() end)
  f.more:SetPoint("RIGHT", f, "RIGHT", 0, 0)
  f.clear = W.iconButton(f, "clear", "Clear all filters", function() UI.ClearFilters() end)
  f.clear:SetPoint("RIGHT", f.more, "LEFT", -4, 0)
  return f
end

-- the second filter row: combat, source type, period, addon, incident
local function BuildMore(win, anchor)
  local m = CreateFrame("Frame", nil, win)
  m:SetHeight(20)
  m:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
  m:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -4)
  m:Hide()
  local function Menu(list, key, b, width)
    local items = {}
    for i = 1, getn(list) do
      local c = list[i]
      items[i] = { label = c[2], value = c[1], checked = UI.filter[key] == c[1] }
    end
    W.openMenu(b, items, function(v) UI.filter[key] = v; UI.ApplyFilter() end, width or 150)
  end
  m.combat = W.textButton(m, "Any time", "Combat state of the incident or the addon's heaviest use", function(b) Menu(VM.COMBAT, "combat", b) end, 96)
  m.combat:SetPoint("LEFT", m, "LEFT", 0, 0)
  m.scope = W.textButton(m, "All sources", "Game UI (FrameXML), shared libraries, addons or EqDebug itself", function(b) Menu(VM.SCOPES, "scope", b, 170) end, 120)
  m.scope:SetPoint("LEFT", m.combat, "RIGHT", 4, 0)
  m.period = W.textButton(m, "Whole recording", "Limit incidents to a recent period", function(b) Menu(VM.PERIODS, "period", b) end, 120)
  m.period:SetPoint("LEFT", m.scope, "RIGHT", 4, 0)
  m.addon = W.textButton(m, "Any addon", "Show one source only", function(b)
    local items = { { label = "Any addon", value = false, checked = UI.filter.addon == nil } }
    local list = VM.Sources(Model() and Model().rows or {}, 18)
    for i = 1, getn(list) do
      items[getn(items) + 1] = { label = list[i].name, value = list[i].name, checked = UI.filter.addon == list[i].name }
    end
    W.openMenu(b, items, function(v) UI.filter.addon = v or nil; UI.ApplyFilter() end, 190)
  end, 130)
  m.addon:SetPoint("LEFT", m.period, "RIGHT", 4, 0)
  m.incident = W.textButton(m, "No incident", "The incident selected on the graph. Click to clear.", function()
    UI.SelectIncident(nil)
  end, 100)
  m.incident:SetPoint("LEFT", m.addon, "RIGHT", 4, 0)
  return m
end

local function BuildResults(win)
  local r = CreateFrame("Frame", nil, win)
  T.backdrop(r, T.c.panel, T.c.border)

  r.head = CreateFrame("Frame", nil, r)
  r.head:SetHeight(16)
  r.head:SetPoint("TOPLEFT", r, "TOPLEFT", 4, -3)
  r.head:SetPoint("TOPRIGHT", r, "TOPRIGHT", -10, -3)
  r.cols = {}
  local defs = { { "source", "Source" }, { "issue", "Issue" }, { "impact", "Impact" }, { "trend", "Trend" } }
  for i = 1, 4 do
    local b = CreateFrame("Button", nil, r.head)
    b:SetHeight(16)
    b.text = W.text(b, 9, T.c.dim, i >= 3 and "RIGHT" or "LEFT")
    b.text:SetAllPoints(b)
    b.text:SetText(defs[i][2])
    b.key = defs[i][1]
    b:SetScript("OnClick", function()
      if UI.filter.sort == b.key then UI.filter.desc = not UI.filter.desc
      else
        UI.filter.sort = b.key
        UI.filter.desc = not (b.key == "source" or b.key == "issue")
      end
      UI.ApplyFilter()
    end)
    W.tip(b, "Sort by " .. string.lower(defs[i][2]))
    r.cols[i] = b
  end

  r.headline = W.text(r, 10, T.c.fg, "LEFT")
  r.headline:SetPoint("TOPLEFT", r.head, "BOTTOMLEFT", 0, -2)
  r.headline:SetPoint("RIGHT", r, "RIGHT", -10, 0)
  r.headline:Hide()

  r.empty = W.text(r, 10, T.c.dim, "CENTER")
  r.empty:SetPoint("CENTER", r, "CENTER", 0, 0)

  r.list = W.list(r, {
    lineHeight = 16,
    make = function(row)
      row.dot = row:CreateTexture(nil, "ARTWORK")
      row.dot:SetTexture(T.icon("dot"))
      row.dot:SetWidth(8)
      row.dot:SetHeight(8)
      row.dot:SetPoint("LEFT", row, "LEFT", 2, 0)
      row.src = W.text(row, 10, T.c.fg, "LEFT")
      row.issue = W.text(row, 10, T.c.fg, "LEFT")
      row.impact = W.text(row, 10, T.c.fg, "RIGHT")
      row.trend = W.text(row, 10, T.c.dim, "RIGHT")
      row.note = W.text(row, 9, T.c.dim, "LEFT")
    end,
    draw = function(row, line) UI.DrawLine(row, line) end,
    click = function(line, button) UI.ClickLine(line, button) end,
    enter = function(line, row)
      local r2 = line.row
      if not r2 then return end
      GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
      GameTooltip:SetText(r2.source, 1, 1, 1, 1, 1)
      GameTooltip:AddLine(r2.issue, 0.8, 0.85, 0.95, 1)
      local conf = T.CONF[r2.confidence]
      GameTooltip:AddLine(conf[1] .. ": " .. conf[2], 0.6, 0.65, 0.75, 1)
      GameTooltip:AddLine("Click to expand. Right-click for this addon's profile.", 0.5, 0.55, 0.65, 1)
      GameTooltip:Show()
    end,
  })
  r.list:SetPoint("TOPLEFT", r.head, "BOTTOMLEFT", 0, -2)
  r.list:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -4, 4)
  return r
end

local COLW = { impact = 78, trend = 52, source = 130 }

local function LayoutColumns(r)
  local c = r.cols
  c[1]:ClearAllPoints(); c[1]:SetPoint("LEFT", r.head, "LEFT", 14, 0); c[1]:SetWidth(COLW.source)
  c[4]:ClearAllPoints(); c[4]:SetPoint("RIGHT", r.head, "RIGHT", 0, 0); c[4]:SetWidth(COLW.trend)
  c[3]:ClearAllPoints(); c[3]:SetPoint("RIGHT", c[4], "LEFT", -4, 0); c[3]:SetWidth(COLW.impact)
  c[2]:ClearAllPoints(); c[2]:SetPoint("LEFT", c[1], "RIGHT", 6, 0); c[2]:SetPoint("RIGHT", c[3], "LEFT", -6, 0)
  for i = 1, 4 do
    local key = c[i].key
    local txt = ({ "Source", "Issue", "Impact", "Trend" })[i]
    if UI.filter.sort == key then txt = txt .. (UI.filter.desc and " v" or " ^") end
    c[i].text:SetText(txt)
  end
end

local ICON_FOR = {
  record = { "record", "Record" }, pause = { "pause", "Pause" },
}

local function BuildToolbar(win)
  local tb = CreateFrame("Frame", nil, win)
  tb:SetHeight(22)
  tb:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 6, 6)
  tb:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -22, 6)
  local defs = {
    { "record", "record", "Record. Starts a recording in the current mode." },
    { "pause", "pause", "Pause or resume. Time spent paused is not recorded." },
    { "stop", "stop", "Stop recording and keep the session." },
    { "reset", "reset", "Reset statistics. Clears the current recording." },
    { "troubleshoot", "wrench", "Troubleshooter. Shows what needs attention, best supported first." },
    { "history", "history", "History. Open, rename, delete, compare or export saved sessions." },
    { "export", "export", "Export. Prepares a diagnostic report for the EqDebug exporter." },
    { "gc", "collect", "Run one garbage collection now (diagnosis only; marked on the timeline)." },
    { "save", "save", "Save this session into SavedVariables." },
  }
  tb.b = {}
  local prev = nil
  for i = 1, getn(defs) do
    local d = defs[i]
    local b = W.iconButton(tb, d[2], d[3], function() UI.Tool(d[1]) end)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("LEFT", tb, "LEFT", 0, 0) end
    tb.b[d[1]] = b
    prev = b
  end
  tb.status = W.text(tb, 9, T.c.dim, "RIGHT")
  tb.status:SetPoint("RIGHT", tb, "RIGHT", 0, 0)
  tb.status:SetPoint("LEFT", prev, "RIGHT", 10, 0)
  tb.live = W.textButton(tb, "Live", "Return to the live recording", function() UI.ViewSession(nil) end, 40)
  tb.live:SetPoint("RIGHT", tb, "RIGHT", 0, 0)
  tb.live:Hide()
  tb.play = W.iconButton(tb, "play", "Play the recording back. Click the graph to place the cursor. Right-click changes the speed.", function(b, button)
    UI.Playback(button)
  end)
  tb.play:SetPoint("RIGHT", tb.live, "LEFT", -4, 0)
  tb.play:Hide()
  return tb
end

function UI.Build()
  if UI.win then return end
  local st = E.Core.Settings()
  local win = CreateFrame("Frame", WIN, UIParent)
  UI.win = win
  win:SetFrameStrata("HIGH")
  win:SetToplevel(true)
  win:SetMovable(true)
  win:SetResizable(true)
  win:SetClampedToScreen(true)
  win:SetMinResize(560, 440)
  win:EnableMouse(true)
  T.backdrop(win, T.c.bg, T.c.border)
  win:SetWidth(st.window.w or 640)
  win:SetHeight(st.window.h or 520)
  win:ClearAllPoints()
  if st.window.point == "TOPLEFT" and st.window.x then
    win:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", st.window.x, st.window.y)
  else
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  end
  win:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, WIN) end

  win.header = BuildHeader(win)
  win.stats = BuildStats(win, win.header)

  win.graph = E.Graph.Create(win, st.graph)
  win.graph:SetPoint("TOPLEFT", win.stats, "BOTTOMLEFT", 0, -6)
  win.graph:SetPoint("TOPRIGHT", win.stats, "BOTTOMRIGHT", 0, -6)
  win.graph:SetHeight(150)
  win.graph.onSelect = function(idx) UI.SelectIncident(idx) end
  win.graph.onCursor = function(t) UI.SetCursor(t) end

  win.filters = BuildFilters(win, win.graph)
  win.more = BuildMore(win, win.filters)
  win.results = BuildResults(win)
  win.toolbar = BuildToolbar(win)
  win.results:SetPoint("TOPLEFT", win.filters, "BOTTOMLEFT", 0, -6)
  win.results:SetPoint("BOTTOMRIGHT", win.toolbar, "TOPRIGHT", 0, 4)
  LayoutColumns(win.results)

  -- troubleshooter chips replace the filter row while active
  win.chips = CreateFrame("Frame", nil, win)
  win.chips:SetHeight(20)
  win.chips:SetAllPoints(win.filters)
  win.chips:Hide()
  local symptoms = {
    { "Spikes", "spikes", "Stutter and sudden freezes" },
    { "Low FPS", "fpsloss", "Steady low frame rate" },
    { "Memory", "leaks", "Memory growth and leaks" },
    { "Lag", "network", "Delay and latency" },
    { "Errors", "errors", "Lua errors" },
    { "Everything", "all", "All findings" },
  }
  local prev = nil
  win.chips.b = {}
  for i = 1, getn(symptoms) do
    local s = symptoms[i]
    local b = W.textButton(win.chips, s[1], s[3], function()
      UI.filter.category = s[2]
      UI.ApplyFilter()
    end, 84)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("LEFT", win.chips, "LEFT", 0, 0) end
    b.cat = s[2]
    win.chips.b[i] = b
    prev = b
  end

  -- resize grip
  local grip = CreateFrame("Button", nil, win)
  grip:SetWidth(16)
  grip:SetHeight(16)
  grip:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -2, 2)
  grip.tex = grip:CreateTexture(nil, "OVERLAY")
  grip.tex:SetAllPoints(grip)
  grip.tex:SetTexture(T.icon("grip"))
  grip.tex:SetVertexColor(0.5, 0.58, 0.72)
  grip:SetScript("OnMouseDown", function() win:StartSizing("BOTTOMRIGHT") end)
  grip:SetScript("OnMouseUp", function()
    win:StopMovingOrSizing()
    SavePosition()
    UI.OnResized()
  end)
  W.tip(grip, "Drag to resize")

  win:SetScript("OnShow", function() UI.Refresh() end)
  win:SetScript("OnHide", function() W.closeMenu(); SavePosition() end)
  win.stats:Place()
end

function UI.OnResized()
  local w = UI.win
  if not w then return end
  w.stats:Place()
  w.graph:Layout()
  w.graph:Refresh()
  if w.panelFrame and w.panelFrame:IsShown() then w.panelFrame:Redraw() end
  UI.Rebuild()
end

-- [[ drawing the list ]]

local function TextWidthChars()
  local w = (UI.win and UI.win.results and UI.win.results:GetWidth()) or 600
  local n = math.floor((w - 60) / 6)
  if n < 40 then n = 40 end
  return n
end

function UI.DrawLine(row, line)
  local T2 = T
  row.dot:Hide(); row.src:Hide(); row.issue:Hide(); row.impact:Hide(); row.trend:Hide(); row.note:Hide()
  if line.kind == "row" then
    local r = line.row
    local sc = T.severity(r.severity)
    row.dot:SetVertexColor(sc[1], sc[2], sc[3])
    row.dot:Show()
    local open = UI.expanded[r.id]
    row.src:ClearAllPoints()
    row.src:SetPoint("LEFT", row, "LEFT", 14, 0)
    row.src:SetWidth(COLW.source)
    row.src:SetText(r.source)
    row.src:Show()
    row.trend:ClearAllPoints()
    row.trend:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.trend:SetWidth(COLW.trend)
    local tt, tc = Trend(r)
    row.trend:SetText(tt)
    row.trend:SetTextColor(tc[1], tc[2], tc[3], 1)
    row.trend:Show()
    row.impact:ClearAllPoints()
    row.impact:SetPoint("RIGHT", row.trend, "LEFT", -4, 0)
    row.impact:SetWidth(COLW.impact)
    row.impact:SetText(r.impactText or "n/a")
    row.impact:Show()
    row.issue:ClearAllPoints()
    row.issue:SetPoint("LEFT", row.src, "RIGHT", 6, 0)
    row.issue:SetPoint("RIGHT", row.impact, "LEFT", -6, 0)
    row.issue:SetText((open and "- " or "+ ") .. r.issue)
    local ic = (UI.selected and r.incidents[1] == UI.selected and r.category == "spikes") and T.c.accent or T.c.fg
    row.issue:SetTextColor(ic[1], ic[2], ic[3], 1)
    row.issue:Show()
  elseif line.kind == "conf" then
    local conf = T.CONF[line.row.confidence]
    row.note:ClearAllPoints()
    row.note:SetPoint("LEFT", row, "LEFT", 28, 0)
    row.note:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    local col = T.c.green
    if line.row.confidence == "likely" then col = T.c.amber elseif line.row.confidence == "inconclusive" then col = T.c.dim end
    row.note:SetText(T.hex(col) .. conf[1] .. "|r  " .. conf[2])
    row.note:SetTextColor(0.6, 0.66, 0.78, 1)
    row.note:Show()
  else
    row.note:ClearAllPoints()
    row.note:SetPoint("LEFT", row, "LEFT", 28, 0)
    row.note:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.note:SetText(line.text)
    local c = (line.kind == "action") and T.c.accent or T.c.dim
    row.note:SetTextColor(c[1], c[2], c[3], 1)
    row.note:Show()
  end
end

function UI.ClickLine(line, button)
  local r = line.row
  if not r then return end
  if button == "RightButton" and line.kind == "row" then
    UI.ShowAddon(r.source)
    return
  end
  if line.kind == "row" and r.category == "spikes" and r.incidents[1] and string.sub(r.id, 1, 6) == "spike:" then
    UI.SelectIncident(r.incidents[1], true)
  end
  UI.expanded[r.id] = not UI.expanded[r.id] or nil
  UI.Rebuild(true)
end

-- [[ filtering and rebuilding ]]

function UI.ApplyFilter()
  UI.Rebuild()
  UI.UpdateFilterButtons()
end

function UI.ClearFilters()
  local keep = UI.filter.findingsOnly
  UI.filter = VM.defaultFilter()
  UI.filter.findingsOnly = keep
  UI.win.filters.search:SetValue("")
  UI.selected = nil
  UI.win.graph:SetSelected(nil)
  UI.ApplyFilter()
end

function UI.ToggleMore()
  local m = UI.win.more
  if m:IsShown() then m:Hide() else m:Show() end
  UI.Relayout()
end

-- the more-filters row changes the space the results use
function UI.Relayout()
  local w = UI.win
  w.results:ClearAllPoints()
  local top = w.chips:IsShown() and w.filters or w.filters
  local anchor = w.more:IsShown() and w.more or w.filters
  w.results:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
  w.results:SetPoint("BOTTOMRIGHT", w.toolbar, "TOPRIGHT", 0, 4)
  w.results.list:Redraw()
end

function UI.UpdateFilterButtons()
  local w = UI.win
  if not w then return end
  local f = UI.filter
  w.filters.cat:SetLabel(Label(f.category, (function()
    local t = {}
    for i = 1, getn(E.Model.CATEGORIES) do t[i] = E.Model.CATEGORIES[i] end
    return t
  end)()))
  w.filters.sev:SetLabel(Label(f.minSeverity, VM.SEVERITIES))
  w.filters.sort:SetLabel("By " .. string.lower(Label(f.sort, VM.SORTS)))
  w.more.combat:SetLabel(Label(f.combat, VM.COMBAT))
  w.more.scope:SetLabel(Label(f.scope, VM.SCOPES))
  w.more.period:SetLabel(Label(f.period, VM.PERIODS))
  w.more.addon:SetLabel(f.addon or "Any addon")
  w.more.incident:SetLabel(UI.selected and ("Incident " .. UI.selected .. " x") or "No incident")
  local dirty = f.combat ~= "any" or f.scope ~= "all" or (f.period or 0) > 0 or f.addon or f.incident
  w.filters.more:SetSelected(dirty and true or false)
  for i = 1, getn(w.chips.b) do w.chips.b[i]:SetSelected(w.chips.b[i].cat == f.category) end
  LayoutColumns(w.results)
end

function UI.Rebuild(keepOffset)
  local w = UI.win
  if not w or not w:IsShown() then return end
  local m = Model()
  local s = Session()
  UI.filter.incident = UI.selected
  local rows = {}
  if m then
    local now = s and s.meta.duration or 0
    rows = VM.Apply(m.rows, UI.filter, now)
  end
  UI.rows = rows
  local lines = VM.Flatten(rows, UI.expanded, TextWidthChars())
  UI.lines = lines
  w.results.list:SetLines(lines, keepOffset)
  -- empty and headline text
  local res = w.results
  if getn(lines) == 0 then
    local msg = "Nothing to show."
    if s and s.series:count() < 5 and not UI.viewed then
      msg = "Press record. Results appear after a few seconds of data."
    elseif m and getn(m.rows) > 0 then
      msg = "No result matches the filters."
    elseif UI.troubleshoot then
      msg = "Nothing needs attention in this recording."
    end
    res.empty:SetText(msg)
    res.empty:Show()
  else
    res.empty:Hide()
  end
  if UI.troubleshoot and m then
    local c = m.counts
    local text = string.format("%d critical, %d warning%s.", c.red, c.amber, c.amber == 1 and "" or "s")
    if s and s.meta.mode == "monitor" then
      text = text .. "  Monitor mode cannot name contributors: switch to Profile and record again."
    end
    res.headline:SetText(text)
    res.headline:Show()
    res.list:ClearAllPoints()
    res.list:SetPoint("TOPLEFT", res.headline, "BOTTOMLEFT", 0, -2)
    res.list:SetPoint("BOTTOMRIGHT", res, "BOTTOMRIGHT", -4, 4)
  else
    res.headline:Hide()
    res.list:ClearAllPoints()
    res.list:SetPoint("TOPLEFT", res.head, "BOTTOMLEFT", 0, -2)
    res.list:SetPoint("BOTTOMRIGHT", res, "BOTTOMRIGHT", -4, 4)
  end
  res.list:Redraw()
end

-- [[ incident selection and playback ]]

function UI.SelectIncident(idx, fromList)
  if UI.selected == idx then idx = nil end
  UI.selected = idx
  UI.filter.incident = nil
  if UI.win then
    UI.win.graph:SetSelected(idx)
    if idx and not fromList then
      -- show the incident's own row, expanded
      UI.filter.incident = idx
      UI.expanded["spike:" .. idx] = true
    end
  end
  UI.ApplyFilter()
end

function UI.SetCursor(t)
  local s = Session()
  if not s or not UI.viewed then return end
  UI.cursor = t
  UI.win.graph:SetCursor(t)
  UI.RefreshStats()
end

-- Playback of a saved session: the cursor moves along the timeline at 1x, 4x or
-- 16x and the live stats show the values under it.
local SPEEDS = { 1, 4, 16 }
UI.speed = 1
function UI.Playback(button)
  if button == "RightButton" then
    local nxt = 1
    for i = 1, getn(SPEEDS) do if SPEEDS[i] == UI.speed then nxt = SPEEDS[i + 1] or SPEEDS[1] end end
    UI.speed = nxt
    E.Core.Print("Playback speed " .. UI.speed .. "x")
    return
  end
  if not UI.viewed then return end
  UI.playing = not UI.playing
  if UI.playing then
    if not UI.cursor then UI.cursor = 0 end
    UI.win:SetScript("OnUpdate", function()
      if not UI.playing then UI.win:SetScript("OnUpdate", nil); return end
      local dur = UI.viewed.meta.duration or 0
      UI.cursor = UI.cursor + arg1 * UI.speed
      if UI.cursor >= dur then
        UI.cursor = dur
        UI.playing = false
        UI.win:SetScript("OnUpdate", nil)
        UI.win.toolbar.play:SetSelected(false)
      end
      UI.win.graph:SetCursor(UI.cursor)
      UI.RefreshStats()
    end)
  else
    UI.win:SetScript("OnUpdate", nil)
  end
  UI.win.toolbar.play:SetSelected(UI.playing and true or false)
end

-- [[ stats row ]]

local function SetCell(c, value, color, note)
  c.value:SetText(value)
  color = color or T.c.fg
  c.value:SetTextColor(color[1], color[2], color[3], 1)
  c.note:SetText(note or "")
end

function UI.RefreshStats()
  local w = UI.win
  if not w then return end
  local cells = w.stats.cells
  local s = Session()
  if UI.viewed and UI.cursor then
    local part = s.series:range(UI.cursor, UI.cursor + 0.5, 1)
    if part.n > 0 then
      local fps = part.fps[1]
      SetCell(cells[1], string.format("%.0f", fps), fps >= 45 and T.c.green or (fps >= 25 and T.c.amber or T.c.red), "low " .. U.fps(part.fmin[1]))
      SetCell(cells[2], part.lat[1] >= 0 and U.ms(part.lat[1]) or "n/a", T.c.fg, U.clock(UI.cursor))
      SetCell(cells[3], part.mem[1] >= 0 and U.kb(part.mem[1]) or "n/a", T.c.fg, "")
    end
  else
    local fps, lat, latAge, mem = LiveValues()
    local fc = T.c.fg
    if fps then fc = fps >= 45 and T.c.green or (fps >= 25 and T.c.amber or T.c.red) end
    local L = s and s.latest or {}
    SetCell(cells[1], fps and string.format("%.0f", fps) or "n/a", fc, L.fmin and ("low " .. U.fps(L.fmin)) or "")
    local lc = T.c.fg
    if lat then lc = lat >= 300 and T.c.red or (lat >= 150 and T.c.amber or T.c.green) end
    SetCell(cells[2], lat and U.ms(lat) or "n/a", lc, latAge and (U.duration(latAge) .. " old") or "")
    SetCell(cells[3], mem and U.kb(mem) or "n/a", T.c.fg, L.alloc and (U.kbRate(L.alloc) .. " alloc") or "")
  end
  local n, worst = 0, 0
  if s then
    n = getn(s.spikes.list)
    for i = 1, n do if s.spikes.list[i].sev > worst then worst = s.spikes.list[i].sev end end
  end
  local sc = T.c.green
  if worst >= 3 then sc = T.c.red elseif worst >= 1 then sc = T.c.amber end
  SetCell(cells[4], tostring(n), sc, n > 0 and E.Spikes.SEVERITY[worst] or "")
end

-- [[ header and toolbar state ]]

local blink = false

function UI.RefreshHeader()
  local w = UI.win
  if not w then return end
  local h = w.header
  local info = T.MODE_INFO[P.mode]
  h.mode:SetLabel(info.name)
  if P.state == "recording" then
    local c = T.c.red
    h.dot:SetVertexColor(c[1], c[2], c[3])
    h.dot:SetAlpha(blink and 1 or 0.35)
    h.state:SetText("REC " .. U.clock(P.SessionTime()))
    h.state:SetTextColor(1, 1, 1, 1)
  elseif P.state == "paused" then
    local c = T.c.amber
    h.dot:SetVertexColor(c[1], c[2], c[3])
    h.dot:SetAlpha(1)
    h.state:SetText("PAUSED " .. U.clock(P.SessionTime()))
  else
    local c = T.c.disabled
    h.dot:SetVertexColor(c[1], c[2], c[3])
    h.dot:SetAlpha(1)
    h.state:SetText(UI.viewed and "VIEWING" or "IDLE")
  end
  local tb = w.toolbar
  local st = P.state
  tb.b.record:SetEnabled2(st ~= "recording" and not UI.viewed)
  tb.b.pause:SetEnabled2((st == "recording" or st == "paused") and not UI.viewed)
  tb.b.pause:SetIcon(st == "paused" and "play" or "pause")
  tb.b.stop:SetEnabled2(st ~= "idle" and not UI.viewed)
  tb.b.reset:SetEnabled2(st ~= "idle" and not UI.viewed)
  tb.b.gc:SetEnabled2(st == "recording" and not UI.viewed)
  tb.b.save:SetEnabled2(not UI.viewed)
  tb.b.troubleshoot:SetSelected(UI.troubleshoot)
  tb.b.history:SetSelected(UI.panel == "history")
  w.header.settings:SetSelected(UI.panel == "settings")
  local s = Session()
  local text = ""
  if s then
    text = (UI.viewed and "Viewing: " .. s.meta.name or (info.name .. "  " .. U.duration(s.meta.duration or 0))) ..
      "  " .. getn(s.spikes.list) .. " incidents"
  end
  tb.status:SetText(text)
  if UI.viewed then tb.live:Show(); tb.play:Show() else tb.live:Hide(); tb.play:Hide() end
  tb.play:SetSelected(UI.playing and true or false)
end

function UI.Tool(name)
  local C = E.Core
  if name == "record" then C.Record()
  elseif name == "pause" then
    if P.state == "paused" then C.Resume() else C.Pause() end
  elseif name == "stop" then C.Stop()
  elseif name == "reset" then
    C.Confirm("Clear the current recording's statistics?", function() C.Reset() end)
  elseif name == "troubleshoot" then UI.ShowTroubleshooter(not UI.troubleshoot)
  elseif name == "history" then UI.TogglePanel("history")
  elseif name == "export" then C.PrepareReport()
  elseif name == "gc" then C.CollectNow()
  elseif name == "save" then C.Save()
  end
  UI.Refresh()
end

function UI.ModeMenu(anchor)
  local items = {}
  for i = 1, getn(E.Session.MODES) do
    local m = E.Session.MODES[i]
    local info = T.MODE_INFO[m]
    local st = P.ModeStatus(m)
    local tip = info.text
    if getn(st.notes) > 0 then tip = tip .. "\n" .. table.concat(st.notes, "\n") end
    items[i] = { label = info.name, value = m, checked = P.mode == m, disabled = not st.ok, tip = tip }
  end
  anchor.menuDown = true
  W.openMenu(anchor, items, function(v) E.Core.SetMode(v) end, 130)
end

-- [[ troubleshooter ]]

function UI.ShowTroubleshooter(on)
  if on == nil then on = true end
  UI.EnsureWindow()
  UI.troubleshoot = on
  UI.filter.findingsOnly = on
  local w = UI.win
  if on then
    UI.filter.sort = "severity"
    UI.filter.desc = true
    UI.filter.category = "all"
    w.filters:Hide()
    w.chips:Show()
    -- expand the first findings so the answer is visible at once
    local m = Model()
    if m then
      local f = E.Model.Findings(m)
      for i = 1, math.min(3, getn(f)) do UI.expanded[f[i].id] = true end
    end
  else
    w.chips:Hide()
    w.filters:Show()
  end
  UI.ClosePanel()
  UI.win:Show()
  UI.Refresh()
end

-- [[ panels: history, settings, addon profile ]]

function UI.EnsureWindow()
  if not UI.win then UI.Build() end
end

function UI.ClosePanel()
  if UI.win and UI.win.panelFrame then UI.win.panelFrame:Hide() end
  UI.panel = nil
end

function UI.TogglePanel(name)
  UI.EnsureWindow()
  if UI.panel == name then
    UI.ClosePanel()
  else
    UI.OpenPanel(name)
  end
  UI.RefreshHeader()
end

function UI.OpenPanel(name, arg)
  UI.EnsureWindow()
  local w = UI.win
  if not w.panelFrame then
    local p = CreateFrame("Frame", nil, w)
    T.backdrop(p, T.c.bg, T.c.borderHover)
    p:SetPoint("TOPLEFT", w.graph, "TOPLEFT", 0, 0)
    p:SetPoint("BOTTOMRIGHT", w.toolbar, "TOPRIGHT", 0, 4)
    p:SetFrameLevel(w.results:GetFrameLevel() + 20)
    p:EnableMouse(true)
    p.title = W.text(p, 12, T.c.fg, "LEFT")
    p.title:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -8)
    p.close = W.iconButton(p, "close", "Close this panel", function() UI.ClosePanel(); UI.RefreshHeader() end)
    p.close:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, -6)
    p.hint = W.text(p, 9, T.c.dim, "LEFT")
    p.hint:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 8, 6)
    p.hint:SetPoint("RIGHT", p, "RIGHT", -8, 0)
    p.list = W.list(p, {
      lineHeight = 17,
      make = function(row)
        row.a = W.text(row, 10, T.c.fg, "LEFT")
        row.b = W.text(row, 10, T.c.dim, "RIGHT")
        row.a:SetPoint("LEFT", row, "LEFT", 4, 0)
        row.b:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        row.a:SetPoint("RIGHT", row.b, "LEFT", -6, 0)
      end,
      draw = function(row, line)
        row.a:SetText(line.a or "")
        row.b:SetText(line.b or "")
        local c = line.color or T.c.fg
        row.a:SetTextColor(c[1], c[2], c[3], 1)
        local c2 = line.color2 or T.c.dim
        row.b:SetTextColor(c2[1], c2[2], c2[3], 1)
        row.bg:SetTexture(line.mark and T.c.panelAlt[1] or 0, line.mark and T.c.panelAlt[2] or 0, line.mark and T.c.panelAlt[3] or 0, line.mark and 1 or 0)
      end,
      click = function(line, button, row) if line.click then line.click(button, row) end end,
    })
    p.list:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -34)
    p.list:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -8, 24)
    p.Redraw = function(self) if UI.panel then UI.BuildPanel(UI.panel, UI.panelArg) end end
    w.panelFrame = p
  end
  UI.panel = name
  UI.panelArg = arg
  w.panelFrame:Show()
  UI.BuildPanel(name, arg)
  UI.win:Show()
end

local function Header(text) return { a = text, color = T.c.accent, mark = true } end

function UI.BuildPanel(name, arg)
  local p = UI.win.panelFrame
  local lines = {}
  local function Add(l) lines[getn(lines) + 1] = l end
  if name == "history" then
    p.title:SetText("History")
    p.hint:SetText("Click a session to open it. Right-click for rename, delete and export. Shift-click two sessions to compare.")
    local db = E.db
    local list = E.Store.List(db)
    Add({ a = "Live recording", b = "current", color = T.c.info, click = function() UI.ViewSession(nil); UI.ClosePanel() end })
    if getn(list) == 0 then Add({ a = "No saved sessions yet. Stop a recording to keep it.", color = T.c.dim }) end
    for i = 1, getn(list) do
      local it = list[i]
      local mark = (UI.compareA == it.id) and "[A] " or ""
      Add({
        a = mark .. it.name, b = U.duration(it.duration) .. "  " .. (it.mode or "?") .. "  " .. it.incidents .. " inc",
        click = function(button)
          if IsShiftKeyDown and IsShiftKeyDown() then UI.PickCompare(it.id)
          elseif button == "RightButton" then UI.SessionMenu(it)
          else UI.ViewSession(it.id); UI.ClosePanel() end
        end,
      })
    end
    if UI.comparison then
      Add(Header("Comparison"))
      local c = UI.comparison
      for i = 1, getn(c.verdict) do Add({ a = c.verdict[i], color = T.c.fg }) end
      for i = 1, getn(c.metrics) do
        local mt = c.metrics[i]
        Add({ a = mt.name, b = (mt.a and string.format("%.1f", mt.a) or "n/a") .. "  ->  " .. (mt.b and string.format("%.1f", mt.b) or "n/a") .. (mt.pct and string.format("  (%+.0f%%)", mt.pct) or "") })
      end
      for i = 1, math.min(getn(c.addons), 6) do
        local a = c.addons[i]
        Add({ a = a.name .. (a.onlyIn and (" (only in " .. a.onlyIn .. ")") or ""), b = string.format("CPU %+.1f ms/s", a.cpuDelta or 0) })
      end
      for i = 1, getn(c.caution) do Add({ a = c.caution[i], color = T.c.amber }) end
    end
  elseif name == "settings" then
    UI.BuildSettings(p, Add)
  elseif name == "addon" then
    UI.BuildAddonPanel(p, arg, Add)
  end
  p.list:SetLines(lines, true)
end

function UI.PickCompare(id)
  if not UI.compareA then
    UI.compareA = id
    E.Core.Print("Session A chosen. Shift-click another session to compare.")
  else
    local a, b = E.Store.Get(E.db, UI.compareA), E.Store.Get(E.db, id)
    if a and b and UI.compareA ~= id then
      local sa, sb = E.Store.Unpack(a), E.Store.Unpack(b)
      UI.comparison = E.Compare.Run(E.Model.Analyze(sa), E.Model.Analyze(sb), sa, sb)
    end
    UI.compareA = nil
  end
  UI.BuildPanel("history")
end

function UI.SessionMenu(it)
  local items = {
    { label = "Open", value = "open" }, { label = "Rename", value = "rename" },
    { label = "Export report", value = "export" }, { label = "Delete", value = "delete" },
  }
  local anchor = UI.win.toolbar.b.history
  anchor.menuDown = false
  W.openMenu(anchor, items, function(v)
    if v == "open" then UI.ViewSession(it.id); UI.ClosePanel()
    elseif v == "rename" then
      UI.Prompt("Rename session", it.name, function(text)
        E.Store.Rename(E.db, it.id, text)
        UI.BuildPanel("history")
      end)
    elseif v == "delete" then
      E.Core.Confirm("Delete the saved session '" .. it.name .. "'? This cannot be undone.", function()
        E.Store.Delete(E.db, it.id)
        if UI.viewed and UI.viewed.meta.id == it.id then UI.ViewSession(nil) end
        UI.BuildPanel("history")
      end)
    elseif v == "export" then
      local pack = E.Store.Get(E.db, it.id)
      if pack then
        local s = E.Store.Unpack(pack)
        local m = E.Model.Analyze(s)
        E.Report.Prepare(E.db, s, m, E.Compat.WallClock())
        E.Core.Print("Report prepared for '" .. it.name .. "'. /reload or log out to write it.")
      end
    end
  end, 140)
end

-- a one-line input box, reused
function UI.Prompt(title, default, onOk)
  if not UI.promptFrame then
    local f = CreateFrame("Frame", "EqDebugPrompt", UIParent)
    f:SetFrameStrata("DIALOG")
    f:SetWidth(280)
    f:SetHeight(76)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
    T.backdrop(f, T.c.bg, T.c.borderHover)
    f.title = W.text(f, 11, T.c.fg, "LEFT")
    f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -8)
    f.edit = W.editBox(f, 264, "")
    f.edit:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -26)
    f.ok = W.textButton(f, "OK", "Confirm", function() f:Hide(); if f.onOk then f.onOk(f.edit:GetText()) end end, 60)
    f.ok:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 6)
    f.cancel = W.textButton(f, "Cancel", "Cancel", function() f:Hide() end, 60)
    f.cancel:SetPoint("RIGHT", f.ok, "LEFT", -4, 0)
    f.edit:SetScript("OnEnterPressed", function() f.ok:GetScript("OnClick")() end)
    f:Hide()
    UI.promptFrame = f
  end
  local f = UI.promptFrame
  f.title:SetText(title)
  f.edit:SetValue(default or "")
  f.onOk = onOk
  f:Show()
  f.edit:SetFocus()
end

-- [[ settings panel ]]

function UI.BuildSettings(p, Add)
  p.title:SetText("Settings")
  p.hint:SetText("Changes apply at once. Thresholds apply to the next recording.")
  local st = E.Core.Settings()
  local function Toggle(label, tip, get, set)
    Add({
      a = label, b = get() and "on" or "off", color2 = get() and T.c.green or T.c.dim,
      click = function() set(not get()); UI.BuildPanel("settings"); if E.UI.widget then E.UI.widget:Apply() end end,
    })
  end
  Add(Header("Recording"))
  Toggle("Start recording at login", "", function() return st.autoStart end, function(v) st.autoStart = v end)
  Toggle("Sample latency and bandwidth", "", function() return st.sampleNetwork ~= false end, function(v) st.sampleNetwork = v end)
  Add({ a = "Per-addon memory reading every", b = st.memoryInterval .. " s  (click to change)", click = function()
    local nxt = { [5] = 10, [10] = 30, [30] = 5 }
    st.memoryInterval = nxt[st.memoryInterval] or 5
    UI.BuildPanel("settings")
  end })
  Add({ a = "Keep saved sessions", b = st.retention.maxSessions .. "  (click to change)", click = function()
    local nxt = { [3] = 5, [5] = 10, [10] = 20, [20] = 3 }
    st.retention.maxSessions = nxt[st.retention.maxSessions] or 10
    E.Store.Prune(E.db, st.retention)
    UI.BuildPanel("settings")
  end })
  Add(Header("Spike thresholds (frame time)"))
  local th = st.thresholds or {}
  st.thresholds = th
  local defaults = E.Spikes.defaults()
  local function Thr(key, label, steps)
    local cur = th[key] or defaults[key]
    Add({ a = label, b = cur .. " ms  (click to change)", click = function()
      local idx = 1
      for i = 1, getn(steps) do if steps[i] == cur then idx = i end end
      th[key] = steps[idx + 1] or steps[1]
      UI.BuildPanel("settings")
    end })
  end
  Thr("moderate", "Moderate above", { 25, 33.3, 40 })
  Thr("high", "High above", { 40, 50, 66 })
  Thr("severe", "Severe above", { 80, 100, 150 })
  Thr("freeze", "Freeze above", { 200, 250, 500 })
  Add(Header("Widget"))
  Toggle("Show the widget", "", function() return st.widget.shown end, function(v) st.widget.shown = v end)
  Toggle("Lock the widget in place", "", function() return st.widget.locked end, function(v) st.widget.locked = v end)
  Toggle("Recording indicator on the widget", "", function() return st.widget.recording end, function(v) st.widget.recording = v end)
  Add(Header("Profiling"))
  Add({ a = "Turn profiling off", b = "monitor mode, scriptProfile off", click = function() E.Core.ProfilingOff() end })
  Add({ a = "Reset window size and position", click = function()
    st.window.w, st.window.h, st.window.point, st.window.x, st.window.y = 640, 520, "CENTER", 0, 0
    UI.win:ClearAllPoints(); UI.win:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    UI.win:SetWidth(640); UI.win:SetHeight(520)
    UI.OnResized()
  end })
  Add(Header("About"))
  Add({ a = "EqDebug " .. E.VERSION, b = "Built on pfDebug (MIT). See THIRD_PARTY_NOTICES." })
  Add({ a = "Unsaved data is lost if the game crashes before SavedVariables are written.", color = T.c.dim })
end

-- [[ addon profile ]]

function UI.ShowAddon(name)
  if not name or name == "Connection" or name == "Unattributed" then return end
  UI.OpenPanel("addon", name)
end

function UI.BuildAddonPanel(p, name, Add)
  p.title:SetText(name)
  p.hint:SetText("Click a section to open it.")
  local s, m = Session(), Model()
  if not s or not m then return end
  local prof = E.Model.AddonProfile(m, s, name)
  local open = UI.profileOpen
  local function Section(key, title, count, fill)
    Add({ a = (open[key] and "- " or "+ ") .. title, b = count and (count .. "") or "", color = T.c.accent, mark = true,
      click = function() open[key] = not open[key] or nil; UI.BuildPanel("addon", name) end })
    if open[key] then fill() end
  end
  Section("overview", "Overview", getn(prof.rows), function()
    for i = 1, getn(prof.rows) do
      local r = prof.rows[i]
      local sc = T.severity(r.severity)
      Add({ a = r.issue, b = r.impactText, color = sc })
    end
    if prof.memKB then Add({ a = "Memory now / highest", b = U.kb(prof.memKB) .. " / " .. U.kb(prof.memMax) }) end
    if prof.errors and prof.errors > 0 then Add({ a = "Lua errors", b = tostring(prof.errors) }) end
    if prof.msgs and prof.msgs > 0 then Add({ a = "Addon messages sent", b = tostring(prof.msgs) }) end
    if getn(prof.rows) == 0 then Add({ a = "No findings recorded for this source.", color = T.c.dim }) end
  end)
  Section("frames", "Frames", getn(prof.frames), function()
    if getn(prof.frames) == 0 then Add({ a = "Needs Deep Scan.", color = T.c.dim }) end
    for i = 1, math.min(getn(prof.frames), 12) do
      local f = prof.frames[i]
      Add({ a = f.name, b = U.ms(f.cpuRate) .. "/s  " .. string.format("%.0f", f.callRate) .. " calls/s",
        click = function() E.Deep.Inspect(f.name) end })
    end
  end)
  Section("events", "Events", getn(prof.events), function()
    if getn(prof.events) == 0 then Add({ a = "Needs Deep Scan with script hooks.", color = T.c.dim }) end
    for i = 1, math.min(getn(prof.events), 12) do
      local e = prof.events[i]
      Add({ a = e.name .. "  (" .. e.frame .. ")", b = U.ms(e.cpu) .. " in " .. e.count })
    end
  end)
  Section("functions", "Functions and globals", getn(prof.functions), function()
    if getn(prof.functions) == 0 then Add({ a = "Needs Deep Scan and scriptProfile.", color = T.c.dim }) end
    for i = 1, math.min(getn(prof.functions), 12) do
      local f = prof.functions[i]
      Add({ a = f.name, b = U.ms(f.cpuRate) .. "/s  incl " .. U.ms(f.incl) })
    end
  end)
  Section("incidents", "Incidents", getn(prof.incidents), function()
    for i = 1, math.min(getn(prof.incidents), 12) do
      local idx = prof.incidents[i]
      local inc = s.spikes.list[idx]
      Add({ a = U.clock(inc.t) .. "  " .. E.Spikes.SEVERITY[inc.sev], b = U.ms(inc.peak),
        click = function() UI.ClosePanel(); UI.SelectIncident(idx) end })
    end
    if getn(prof.incidents) == 0 then Add({ a = "Not among the top CPU users of any incident.", color = T.c.dim }) end
  end)
  Section("advice", "Recommendations", getn(prof.recommendations), function()
    for i = 1, getn(prof.recommendations) do Add({ a = prof.recommendations[i], color = T.c.fg }) end
    if getn(prof.recommendations) == 0 then Add({ a = "Nothing to act on.", color = T.c.dim }) end
  end)
end

-- [[ viewing a saved session ]]

function UI.ViewSession(id)
  UI.EnsureWindow()
  if not id then
    UI.viewed, UI.viewedModel, UI.cursor = nil, nil, nil
    UI.win.graph:SetCursor(nil)
  else
    local pack = E.Store.Get(E.db, id)
    if not pack then return end
    UI.viewed = E.Store.Unpack(pack)
    UI.viewedModel = nil
    UI.cursor = nil
  end
  UI.selected = nil
  UI.expanded = {}
  UI.win.graph:SetSelected(nil)
  UI.win.graph:SetSource(Session(), function(idx) UI.SelectIncident(idx) end)
  UI.win:Show()
  UI.Refresh()
end

-- [[ refresh ]]

function UI.Refresh()
  if UI.widget then UI.widget:Apply() end
  local w = UI.win
  if not w or not w:IsShown() then return end
  w.graph:SetSource(Session(), function(idx) UI.SelectIncident(idx) end)
  UI.RefreshStats()
  UI.RefreshHeader()
  UI.UpdateFilterButtons()
  UI.Rebuild(true)
  if UI.panel and w.panelFrame and w.panelFrame:IsShown() then UI.BuildPanel(UI.panel, UI.panelArg) end
end

-- called once a second by the profiler
local lastModelAt = -1
function UI.OnSecond(s, now)
  blink = not blink
  if UI.widget then UI.widget:Tick() end
  local w = UI.win
  if not w or not w:IsShown() or UI.viewed then return end
  UI.RefreshStats()
  UI.RefreshHeader()
  w.graph:Refresh()
  -- the model refreshes every few seconds; the list only when it changed
  local m = E.Core.GetModel()
  if E.Core.modelAt ~= lastModelAt then
    lastModelAt = E.Core.modelAt
    UI.Rebuild(true)
    if UI.panel == "addon" then UI.BuildPanel("addon", UI.panelArg) end
  end
end

function UI.Toggle()
  UI.EnsureWindow()
  if UI.win:IsShown() then UI.win:Hide() else UI.win:Show() end
end

function UI.ToggleWidget()
  local st = E.Core.Settings()
  st.widget.shown = not st.widget.shown
  if UI.widget then UI.widget:Apply() end
end

function UI.Init()
  if E.WidgetUI then UI.widget = E.WidgetUI.Create() end
end

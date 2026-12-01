-- EqDebug: the performance timeline.
--
-- One panel per enabled metric (separate scales, so incompatible units never
-- share an axis), a marker strip for combat, incidents and manual collections,
-- hover details, click-to-select incidents and a playback cursor.
--
-- Everything is a pool of textures made once and reused: a sample never creates
-- a frame or a texture. Long recordings are reduced to the column count by
-- Series:range, which keeps the worst value of each bucket.

local E = EqDebug
local T = E.Theme
local W = E.Widgets
local G = E.GraphData
local U = E.Util
local Gr = {}
E.Graph = Gr

local getn = table.getn

local COL_W = 3            -- pixels per column
local HEADER_H = 22
local STRIP_H = 10
local MAX_PANELS = 4

local SHORT = { fps = "FPS", frame = "ms", latency = "Lat", cpu = "CPU", memory = "Mem", alloc = "Alloc", gc = "GC", errors = "Err" }
local TIPS = {
  fps = "Frames per second. The red tick marks the slowest moment inside a column.",
  frame = "Longest frame time in each column, in milliseconds.",
  latency = "Home latency. Stored only when the client's value changes, so it is stepwise.",
  cpu = "Lua script CPU per second. Needs Profile or Deep Scan mode.",
  memory = "Lua memory. The tick shows the highest value inside a column.",
  alloc = "Allocation rate in KB per second. Needs a measurement; unavailable shows an empty panel.",
  gc = "Garbage collections per column.",
  errors = "Lua errors per column.",
}

local function Fmt(m, v)
  if v == nil then return "n/a" end
  if m.unit == "KB" then return U.kb(v) end
  if m.unit == "KB/s" then return U.kbRate(v) end
  if m.unit == "ms" then return U.ms(v) end
  if m.unit == "ms/s" then return U.ms(v) .. "/s" end
  if m.unit == "fps" then return string.format("%.0f", v) end
  return string.format("%.0f", v)
end
Gr.Fmt = Fmt

local function Panel(g, key)
  local p = g.panels[key]
  if p then return p end
  p = CreateFrame("Frame", nil, g)
  p.bg = p:CreateTexture(nil, "BACKGROUND")
  p.bg:SetAllPoints(p)
  p.bg:SetTexture(T.c.panel[1], T.c.panel[2], T.c.panel[3], 1)
  p.bars, p.ticks = {}, {}
  p.label = W.text(p, 9, T.c.dim, "LEFT")
  p.label:SetPoint("TOPLEFT", p, "TOPLEFT", 3, -2)
  p.base = p:CreateTexture(nil, "ARTWORK")
  p.base:SetHeight(1)
  p.base:SetTexture(1, 1, 1, 0.35)
  p.base:Hide()
  p.key = key
  g.panels[key] = p
  return p
end

local function Pool(p, kind, i, color)
  local list = (kind == "bar") and p.bars or p.ticks
  local t = list[i]
  if not t then
    t = p:CreateTexture(nil, "ARTWORK")
    list[i] = t
  end
  return t
end

-- [[ construction ]]

local function Build(g, parent, settings)
  g.panels = {}
  g.active = {}       -- enabled metric keys in toggle order
  g.chips = {}
  g.ranges = {}
  g.part = nil
  g.cols = 100
  g.hoverCol = nil
  g.cursor = nil
  g.settings = settings

  -- header: metric chips on the left, range buttons on the right
  local x = 0
  for i = 1, getn(G.METRICS) do
    local m = G.METRICS[i]
    local chip = W.textButton(g, SHORT[m.key], function()
      return m.label, TIPS[m.key]
    end, function() g:Toggle(m.key) end, 32)
    chip:SetHeight(18)
    chip:SetPoint("TOPLEFT", g, "TOPLEFT", x, 0)
    x = x + 34
    g.chips[m.key] = chip
  end
  local rx = 0
  for i = getn(G.RANGES), 1, -1 do
    local r = G.RANGES[i]
    local b = W.textButton(g, r[2], "Show the last " .. (r[1] == 0 and "whole recording" or r[2]), function()
      g:SetRange(r[1])
    end, 30)
    b:SetHeight(18)
    b:SetPoint("TOPRIGHT", g, "TOPRIGHT", -rx, 0)
    rx = rx + 32
    g.ranges[r[1]] = b
  end

  g.body = CreateFrame("Frame", nil, g)
  g.body:SetPoint("TOPLEFT", g, "TOPLEFT", 0, -HEADER_H)
  g.body:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", 0, 0)

  -- marker strip: three rows (combat, incidents, collections)
  g.strip = { combat = {}, inc = {}, gc = {} }
  g.hoverLine = g.body:CreateTexture(nil, "OVERLAY")
  g.hoverLine:SetWidth(1)
  g.hoverLine:SetTexture(1, 1, 1, 0.5)
  g.hoverLine:Hide()
  g.sel = g.body:CreateTexture(nil, "OVERLAY")
  g.sel:SetTexture(T.c.accent[1], T.c.accent[2], T.c.accent[3], 0.35)
  g.sel:Hide()
  g.cursorLine = g.body:CreateTexture(nil, "OVERLAY")
  g.cursorLine:SetWidth(1)
  g.cursorLine:SetTexture(T.c.info[1], T.c.info[2], T.c.info[3], 1)
  g.cursorLine:Hide()

  g.hit = CreateFrame("Button", nil, g.body)
  g.hit:SetAllPoints(g.body)
  g.hit:RegisterForClicks("LeftButtonUp")
  g.hit:SetFrameLevel(g.body:GetFrameLevel() + 10)
  g.hit:SetScript("OnEnter", function()
    g.hit:SetScript("OnUpdate", function() g:Hover() end)
  end)
  g.hit:SetScript("OnLeave", function()
    g.hit:SetScript("OnUpdate", nil)
    g.hoverCol = nil
    g.hoverLine:Hide()
    GameTooltip:Hide()
  end)
  g.hit:SetScript("OnClick", function() g:Click() end)

  g:SetScript("OnSizeChanged", function() g:Layout() end)
  g:ApplySettings()
  return g
end

-- [[ methods, attached to every graph frame ]]

Gr.ColumnOfTime = G.columnOfTime

local function Methods()
  local M = {}

  function M.ApplySettings(g)
    local st = g.settings
    g.active = {}
    -- keep the order stable: the metric list order
    for i = 1, getn(G.METRICS) do
      local k = G.METRICS[i].key
      if st.metrics[k] and getn(g.active) < MAX_PANELS then g.active[getn(g.active) + 1] = k end
    end
    for k, chip in pairs(g.chips) do chip:SetSelected(st.metrics[k] and true or false) end
    for r, b in pairs(g.ranges) do b:SetSelected(r == st.range) end
  end

  function M.Toggle(g, key)
    local st = g.settings
    if st.metrics[key] then
      st.metrics[key] = nil
    else
      -- at most MAX_PANELS: the oldest enabled one makes room
      local n = 0
      for _ in pairs(st.metrics) do n = n + 1 end
      if n >= MAX_PANELS then
        for i = 1, getn(G.METRICS) do
          local k = G.METRICS[i].key
          if st.metrics[k] then st.metrics[k] = nil; break end
        end
      end
      st.metrics[key] = true
    end
    g:ApplySettings()
    g:Layout()
    g:Refresh()
  end

  function M.SetRange(g, r)
    g.settings.range = r
    g:ApplySettings()
    g:Refresh()
  end

  function M.SetSource(g, session, onSelect)
    g.session = session
    g.onSelect = onSelect
    g:Refresh()
  end

  function M.SetSelected(g, idx)
    g.selected = idx
    g:DrawSelection()
  end

  function M.SetCursor(g, t)
    g.cursor = t
    g:DrawCursor()
  end

  -- [[ layout ]]

  function M.Layout(g)
    local w = g.body:GetWidth()
    local h = g.body:GetHeight()
    if not w or w < 20 then return end
    local cols = math.floor(w / COL_W)
    if cols < 10 then cols = 10 end
    g.cols = cols
    local count = getn(g.active)
    local area = h - STRIP_H
    if count == 0 then count = 1 end
    local ph = math.floor(area / count) - 2
    if ph < 14 then ph = 14 end
    g.panelH = ph
    for k, p in pairs(g.panels) do p:Hide() end
    for i = 1, getn(g.active) do
      local p = Panel(g, g.active[i])
      p:ClearAllPoints()
      p:SetPoint("TOPLEFT", g.body, "TOPLEFT", 0, -(i - 1) * (ph + 2))
      p:SetPoint("RIGHT", g.body, "RIGHT", 0, 0)
      p:SetHeight(ph)
      p:Show()
    end
    -- strip
    for q = 1, g.cols do
      for _, kind in ipairs({ "combat", "inc", "gc" }) do
        local list = g.strip[kind]
        if not list[q] then
          local t = g.body:CreateTexture(nil, "ARTWORK")
          t:SetWidth(COL_W - 1)
          list[q] = t
        end
      end
    end
  end

  -- [[ drawing ]]

  function M.Refresh(g)
    local s = g.session
    if not s or not g.body:GetWidth() then return end
    if not g.layoutDone then
      g:Layout()
      g.layoutDone = true
    end
    local dur = s.meta.duration or 0
    if s.latest and s.latest.t and s.latest.t > dur then dur = s.latest.t end
    local t0, t1 = G.window(dur, g.settings.range)
    g.t0, g.t1 = t0, t1
    local part = G.build(s.series, t0, t1, g.cols)
    g.part = part
    local n = part.n
    for i = 1, getn(g.active) do
      g:DrawPanel(Panel(g, g.active[i]), G.metric(g.active[i]), part, s)
    end
    -- strip and incidents
    local incs = s.spikes.list
    g.incMap = G.incidentColumns(incs, part)
    local manual = {}
    for i = 1, getn(s.marks) do
      local mk = s.marks[i]
      if mk.kind == "gc-manual" and mk.t >= t0 and mk.t <= t1 then
        local c = Gr.ColumnOfTime(part, mk.t)
        if c then manual[c] = true end
      end
    end
    local base = 0
    for c = 1, g.cols do
      local tc, ti, tg = g.strip.combat[c], g.strip.inc[c], g.strip.gc[c]
      if c <= n then
        local x = (c - 1) * COL_W
        tc:ClearAllPoints()
        tc:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", x, 0)
        tc:SetHeight(3)
        if part.cmb[c] > 0 then
          tc:SetTexture(T.c.info[1], T.c.info[2], T.c.info[3], 0.9)
          tc:Show()
        else
          tc:Hide()
        end
        ti:ClearAllPoints()
        ti:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", x, 3)
        ti:SetHeight(4)
        local idx = g.incMap[c]
        if idx then
          local col = T.severity(incs[idx].sev >= 3 and 2 or 1)
          ti:SetTexture(col[1], col[2], col[3], 1)
          ti:Show()
        else
          ti:Hide()
        end
        tg:ClearAllPoints()
        tg:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", x, 7)
        tg:SetHeight(3)
        if manual[c] then
          tg:SetTexture(1, 1, 1, 1)
          tg:Show()
        else
          tg:Hide()
        end
      else
        tc:Hide(); ti:Hide(); tg:Hide()
      end
    end
    g:DrawSelection()
    g:DrawCursor()
  end

  function M.DrawPanel(g, p, m, part, s)
    local scale = G.scale(part, m)
    local ph = g.panelH
    local c = m.color
    if not scale then
      for i = 1, getn(p.bars) do p.bars[i]:Hide() end
      for i = 1, getn(p.ticks) do p.ticks[i]:Hide() end
      p.base:Hide()
      p.label:SetText(m.label .. "  |cff738199unavailable in this recording|r")
      return
    end
    local lh = ph - 12
    if lh < 4 then lh = 4 end
    p.label:SetText(m.label .. "  |cff8a96admin " .. Fmt(m, scale.min) .. "  avg " .. Fmt(m, scale.avg) .. "  max " .. Fmt(m, scale.max) .. "|r")
    local colA = part[m.col]
    local colT = m.tick and part[m.tick] or nil
    for i = 1, g.cols do
      local bar = Pool(p, "bar", i)
      local tick = Pool(p, "tick", i)
      if i <= part.n and colA[i] >= 0 then
        local f = G.fraction(colA[i], scale.lo, scale.hi)
        local h = math.floor(f * lh + 0.5)
        if h < 1 then h = 1 end
        bar:ClearAllPoints()
        bar:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", (i - 1) * COL_W, 0)
        bar:SetWidth(COL_W - 1)
        bar:SetHeight(h)
        bar:SetTexture(c[1], c[2], c[3], 0.85)
        bar:Show()
        local showTick = false
        if colT and colT[i] >= 0 then
          if m.worst == "low" then showTick = colT[i] < colA[i] * 0.6
          else showTick = colT[i] > colA[i] * 1.05 end
        end
        if showTick then
          local th = math.floor(G.fraction(colT[i], scale.lo, scale.hi) * lh + 0.5)
          if th < 1 then th = 1 end
          tick:ClearAllPoints()
          tick:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", (i - 1) * COL_W, th - 1)
          tick:SetWidth(COL_W - 1)
          tick:SetHeight(2)
          local tc = (m.worst == "low") and T.c.red or T.c.fg
          tick:SetTexture(tc[1], tc[2], tc[3], 1)
          tick:Show()
        else
          tick:Hide()
        end
      else
        bar:Hide()
        tick:Hide()
      end
    end
    for i = g.cols + 1, getn(p.bars) do p.bars[i]:Hide() end
    for i = g.cols + 1, getn(p.ticks) do p.ticks[i]:Hide() end
    -- baseline: the session's own baseline fps, or the median latency
    local ref = nil
    if m.key == "fps" then ref = s.spikes.baselineFps and s.spikes:baselineFps() or nil
    elseif m.key == "latency" and s.net and s.net.n >= 3 then ref = U.median(s.net.v, s.net.n) end
    if ref and ref > scale.lo and ref < scale.hi then
      local y = math.floor(G.fraction(ref, scale.lo, scale.hi) * lh + 0.5)
      p.base:ClearAllPoints()
      p.base:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, y)
      p.base:SetPoint("RIGHT", p, "RIGHT", 0, 0)
      p.base:Show()
    else
      p.base:Hide()
    end
  end

  function M.DrawSelection(g)
    local part = g.part
    if not part or not g.selected or not g.session then g.sel:Hide(); return end
    local inc = g.session.spikes.list[g.selected]
    if not inc then g.sel:Hide(); return end
    local c = Gr.ColumnOfTime(part, inc.t)
    if not c then g.sel:Hide(); return end
    g.sel:ClearAllPoints()
    g.sel:SetPoint("TOPLEFT", g.body, "TOPLEFT", (c - 1) * COL_W - 1, 0)
    g.sel:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", (c - 1) * COL_W - 1, 0)
    g.sel:SetWidth(COL_W + 1)
    g.sel:Show()
  end

  function M.DrawCursor(g)
    local part = g.part
    if not part or not g.cursor then g.cursorLine:Hide(); return end
    local c = Gr.ColumnOfTime(part, g.cursor)
    if not c then g.cursorLine:Hide(); return end
    g.cursorLine:ClearAllPoints()
    g.cursorLine:SetPoint("TOPLEFT", g.body, "TOPLEFT", (c - 1) * COL_W + 1, 0)
    g.cursorLine:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", (c - 1) * COL_W + 1, 0)
    g.cursorLine:Show()
  end

  -- [[ pointer ]]

  function M.ColumnUnderCursor(g)
    local x = GetCursorPosition() / g.body:GetEffectiveScale()
    local left = g.body:GetLeft()
    if not left then return nil end
    return G.columnAt(x - left, g.cols * COL_W, g.cols)
  end

  function M.Hover(g)
    local part = g.part
    if not part then return end
    local c = g:ColumnUnderCursor()
    if c and c > part.n then c = nil end
    if c == g.hoverCol then return end
    g.hoverCol = c
    if not c then
      g.hoverLine:Hide()
      GameTooltip:Hide()
      return
    end
    g.hoverLine:ClearAllPoints()
    g.hoverLine:SetPoint("TOPLEFT", g.body, "TOPLEFT", (c - 1) * COL_W + 1, 0)
    g.hoverLine:SetPoint("BOTTOMLEFT", g.body, "BOTTOMLEFT", (c - 1) * COL_W + 1, 0)
    g.hoverLine:Show()
    GameTooltip:SetOwner(g.hit, "ANCHOR_CURSOR")
    GameTooltip:SetText(U.clock(part.t[c]) .. "  (" .. U.duration(part.w[c]) .. ")", 1, 1, 1, 1, 1)
    for i = 1, getn(g.active) do
      local m = G.metric(g.active[i])
      local v = part[m.col][c]
      local text = (v >= 0) and Fmt(m, v) or "n/a"
      local mc = m.color
      GameTooltip:AddDoubleLine(m.label, text, mc[1], mc[2], mc[3], 1, 1, 1)
    end
    if part.cmb[c] > 0 then GameTooltip:AddLine("In combat", T.c.info[1], T.c.info[2], T.c.info[3]) end
    local idx = g.incMap and g.incMap[c]
    if idx then
      local inc = g.session.spikes.list[idx]
      local names = E.Spikes.SEVERITY
      local col = T.severity(inc.sev >= 3 and 2 or 1)
      GameTooltip:AddLine(" ")
      GameTooltip:AddLine("Incident: " .. names[inc.sev] .. ", " .. U.ms(inc.peak), col[1], col[2], col[3])
      if inc.culprits and inc.culprits[1] then
        GameTooltip:AddLine("Top CPU: " .. inc.culprits[1].addon .. " " .. U.ms(inc.culprits[1].ms), 0.8, 0.8, 0.8)
      end
      GameTooltip:AddLine("Click to inspect", 0.6, 0.6, 0.6)
    end
    GameTooltip:Show()
  end

  function M.Click(g)
    local c = g:ColumnUnderCursor()
    if not c or not g.part or c > g.part.n then return end
    -- the nearest incident within two columns wins
    local best, bd = nil, 3
    for col, idx in pairs(g.incMap or {}) do
      local d = math.abs(col - c)
      if d < bd then best, bd = idx, d end
    end
    if best then
      if g.onSelect then g.onSelect(best) end
    elseif g.onCursor then
      g.onCursor(g.part.t[c])
    end
  end

  return M
end

local M = Methods()

function Gr.Create(parent, settings)
  local g = CreateFrame("Frame", nil, parent)
  for k, v in pairs(M) do g[k] = v end
  return Build(g, parent, settings)
end

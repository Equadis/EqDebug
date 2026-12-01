-- EqDebug: interface widgets. Plain frames and textures only: no ScrollFrame
-- (scrolling moves which lines a fixed set of row frames shows), no templates
-- other than the client's fonts. Every control is 20 px high.
--
-- Event handlers read the client's `this` and `arg1` globals, which 1.12 sets
-- for every script, and capture the control in a closure where they need it.

local E = EqDebug
local T = E.Theme
local W = {}
E.Widgets = W

local getn = table.getn

W.HEIGHT = 20

-- [[ tooltips ]]
-- GameTooltip keeps the previous tooltip's lines after SetOwner and Hide, so a
-- tooltip is always opened with SetText, which clears them.

function W.tip(frame, source)
  -- source: a string, or a function returning title, line, line, ...
  frame.tipSource = source
  frame:SetScript("OnEnter", function()
    local f = this
    if f.OnHover then f:OnHover(true) end
    local s = f.tipSource
    if not s then return end
    GameTooltip:SetOwner(f, "ANCHOR_TOP")
    local title, a, b, c, d, e = s, nil, nil, nil, nil, nil
    if type(s) == "function" then title, a, b, c, d, e = s(f) end
    if not title then return end
    GameTooltip:SetText(title, 1, 1, 1, 1, 1)
    local extra = { a, b, c, d, e }
    for i = 1, 5 do
      if extra[i] then GameTooltip:AddLine(extra[i], 0.7, 0.75, 0.85, 1) end
    end
    GameTooltip:Show()
  end)
  frame:SetScript("OnLeave", function()
    local f = this
    if f.OnHover then f:OnHover(false) end
    GameTooltip:Hide()
  end)
end

-- [[ text ]]

function W.text(parent, size, color, justify, layer)
  local fs = parent:CreateFontString(nil, layer or "OVERLAY")
  fs:SetFont(T.FONT, size or 10)
  color = color or T.c.fg
  fs:SetTextColor(color[1], color[2], color[3], 1)
  fs:SetJustifyH(justify or "LEFT")
  return fs
end

-- [[ buttons ]]

local function Paint(b)
  local c = T.c
  local border = c.border
  local bg = c.panel
  if b.disabled then
    border = c.border
    b.icon:SetVertexColor(c.disabled[1], c.disabled[2], c.disabled[3])
  elseif b.selected then
    border = c.accent
    b.icon:SetVertexColor(c.accent[1], c.accent[2], c.accent[3])
  elseif b.hovered then
    border = c.borderHover
    bg = c.panelAlt
    b.icon:SetVertexColor(1, 1, 1)
  else
    b.icon:SetVertexColor(0.78, 0.84, 0.95)
  end
  T.backdrop(b, bg, border)
end

local function MakeButton(parent, size)
  local b = CreateFrame("Button", nil, parent)
  b:SetWidth(size)
  b:SetHeight(W.HEIGHT)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.disabled, b.selected, b.hovered = false, false, false
  b.OnHover = function(self, on)
    self.hovered = on
    Paint(self)
  end
  b.SetEnabled2 = function(self, on)
    self.disabled = not on
    if on then self:EnableMouse(true) end
    Paint(self)
  end
  b.SetSelected = function(self, on)
    self.selected = on and true or false
    Paint(self)
  end
  b.Refresh = Paint
  return b
end

-- a square icon button
function W.iconButton(parent, icon, tip, onClick)
  local b = MakeButton(parent, W.HEIGHT)
  b.icon:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.icon:SetWidth(14)
  b.icon:SetHeight(14)
  b.icon:SetTexture(T.icon(icon))
  b.SetIcon = function(self, name) self.icon:SetTexture(T.icon(name)) end
  b:SetScript("OnClick", function()
    if not b.disabled and onClick then onClick(b, arg1) end
  end)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  W.tip(b, tip)
  Paint(b)
  return b
end

-- a text button of the same height
function W.textButton(parent, label, tip, onClick, width)
  local b = MakeButton(parent, width or 60)
  b.icon:Hide()
  b.label = W.text(b, 10, T.c.fg, "CENTER")
  b.label:SetPoint("LEFT", b, "LEFT", 4, 0)
  b.label:SetPoint("RIGHT", b, "RIGHT", -4, 0)
  b.label:SetText(label)
  b.SetLabel = function(self, t) self.label:SetText(t) end
  -- the label takes the colour the icon would
  b.icon.SetVertexColor = function(_, r, g, bl) b.label:SetTextColor(r, g, bl, 1) end
  b:SetScript("OnClick", function()
    if not b.disabled and onClick then onClick(b, arg1) end
  end)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  W.tip(b, tip)
  Paint(b)
  return b
end

-- [[ search box ]]

function W.editBox(parent, width, placeholder, onChange)
  local e = CreateFrame("EditBox", nil, parent)
  e:SetWidth(width)
  e:SetHeight(W.HEIGHT)
  e:SetAutoFocus(false)
  e:SetFont(T.FONT, 10)
  e:SetTextColor(1, 1, 1, 1)
  e:SetTextInsets(6, 6, 0, 0)
  T.backdrop(e, T.c.panel, T.c.border)
  e.hint = W.text(e, 10, T.c.disabled, "LEFT")
  e.hint:SetPoint("LEFT", e, "LEFT", 6, 0)
  e.hint:SetText(placeholder or "")
  local function Sync()
    if e:GetText() == "" and not e.focused then e.hint:Show() else e.hint:Hide() end
  end
  e:SetScript("OnEditFocusGained", function()
    e.focused = true
    local c = T.c.accent
    e:SetBackdropBorderColor(c[1], c[2], c[3], 1)
    Sync()
  end)
  e:SetScript("OnEditFocusLost", function()
    e.focused = false
    local c = T.c.border
    e:SetBackdropBorderColor(c[1], c[2], c[3], 1)
    Sync()
  end)
  e:SetScript("OnEscapePressed", function() e:ClearFocus() end)
  e:SetScript("OnEnterPressed", function() e:ClearFocus() end)
  e:SetScript("OnTextChanged", function()
    Sync()
    if onChange then onChange(e:GetText()) end
  end)
  e.SetValue = function(self, t)
    self:SetText(t or "")
    Sync()
  end
  Sync()
  return e
end

-- [[ popup menu: one shared frame ]]

local menu = nil
local MENU_ROW = 18

local function BuildMenu()
  menu = CreateFrame("Frame", "EqDebugMenu", UIParent)
  menu:SetFrameStrata("TOOLTIP")
  menu:EnableMouse(true)
  T.backdrop(menu, T.c.bg, T.c.borderHover)
  menu.rows = {}
  menu:Hide()
  -- clicking elsewhere closes it: a transparent catcher behind the menu
  menu.catcher = CreateFrame("Button", nil, UIParent)
  menu.catcher:SetFrameStrata("DIALOG")
  menu.catcher:SetAllPoints(UIParent)
  menu.catcher:Hide()
  menu.catcher:SetScript("OnClick", function() W.closeMenu() end)
  menu.catcher:RegisterForClicks("LeftButtonUp", "RightButtonUp")
end

function W.closeMenu()
  if menu then
    menu:Hide()
    menu.catcher:Hide()
  end
end

-- items: array of { label, value, checked, disabled, tip }
function W.openMenu(anchor, items, onPick, width)
  if not menu then BuildMenu() end
  width = width or 150
  local n = getn(items)
  menu:SetWidth(width)
  menu:SetHeight(n * MENU_ROW + 4)
  menu:ClearAllPoints()
  menu:SetPoint("BOTTOMLEFT", anchor, "TOPLEFT", 0, 2)
  if anchor.menuDown then
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -2)
  end
  for i = 1, n do
    local r = menu.rows[i]
    if not r then
      r = CreateFrame("Button", nil, menu)
      r:SetHeight(MENU_ROW)
      r.hl = r:CreateTexture(nil, "BACKGROUND")
      r.hl:SetAllPoints(r)
      r.hl:SetTexture(T.c.panelAlt[1], T.c.panelAlt[2], T.c.panelAlt[3], 1)
      r.hl:Hide()
      r.text = W.text(r, 10, T.c.fg, "LEFT")
      r.text:SetPoint("LEFT", r, "LEFT", 8, 0)
      r.text:SetPoint("RIGHT", r, "RIGHT", -6, 0)
      r:SetScript("OnEnter", function()
        r.hl:Show()
        if r.tipText then
          GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
          GameTooltip:SetText(r.tipText, 1, 1, 1, 1, 1)
          GameTooltip:Show()
        end
      end)
      r:SetScript("OnLeave", function()
        r.hl:Hide()
        GameTooltip:Hide()
      end)
      r:SetScript("OnClick", function()
        if r.disabled then return end
        W.closeMenu()
        if menu.onPick then menu.onPick(r.value, r.label) end
      end)
      menu.rows[i] = r
    end
    local it = items[i]
    r.value, r.label, r.disabled, r.tipText = it.value, it.label, it.disabled, it.tip
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", menu, "TOPLEFT", 2, -2 - (i - 1) * MENU_ROW)
    r:SetPoint("RIGHT", menu, "RIGHT", -2, 0)
    local mark = it.checked and "> " or "  "
    r.text:SetText(mark .. it.label)
    local c = it.disabled and T.c.disabled or (it.checked and T.c.accent or T.c.fg)
    r.text:SetTextColor(c[1], c[2], c[3], 1)
    r:Show()
  end
  for i = n + 1, getn(menu.rows) do menu.rows[i]:Hide() end
  menu.onPick = onPick
  menu.catcher:Show()
  menu:Show()
end

-- [[ virtual list ]]
-- A fixed set of row frames shows `lines[offset + 1 ...]`. The wheel and a thin
-- scroll bar change the offset. Nothing is created per line of data.

-- opts: lineHeight, make(row) builds a row's children once, draw(row, line, index),
--       click(line, button), enter(line, row), leave(line, row)
function W.list(parent, opts)
  local L = CreateFrame("Frame", nil, parent)
  L.lineH = opts.lineHeight or 16
  L.lines = {}
  L.offset = 0
  L.rows = {}
  L.opts = opts
  L:EnableMouseWheel(true)
  L:SetScript("OnMouseWheel", function()
    L:Scroll(arg1 > 0 and -3 or 3)
  end)

  L.bar = L:CreateTexture(nil, "ARTWORK")
  L.bar:SetTexture(T.c.border[1], T.c.border[2], T.c.border[3], 1)
  L.bar:SetWidth(3)
  L.bar:SetPoint("TOPRIGHT", L, "TOPRIGHT", 0, 0)
  L.bar:SetPoint("BOTTOMRIGHT", L, "BOTTOMRIGHT", 0, 0)
  L.thumb = L:CreateTexture(nil, "OVERLAY")
  L.thumb:SetTexture(T.c.borderHover[1], T.c.borderHover[2], T.c.borderHover[3], 1)
  L.thumb:SetWidth(3)

  function L:Visible()
    local v = math.floor(self:GetHeight() / self.lineH)
    if v < 1 then v = 1 end
    return v
  end

  function L:Build()
    local want = self:Visible()
    for i = 1, want do
      local r = self.rows[i]
      if not r then
        r = CreateFrame("Button", nil, self)
        r:SetHeight(self.lineH)
        r.bg = r:CreateTexture(nil, "BACKGROUND")
        r.bg:SetAllPoints(r)
        r.bg:SetTexture(0, 0, 0, 0)
        r.index = i
        if opts.make then opts.make(r) end
        r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        r:SetScript("OnClick", function()
          if r.line and opts.click then opts.click(r.line, arg1, r) end
        end)
        r:SetScript("OnEnter", function()
          r.bg:SetTexture(T.c.panelAlt[1], T.c.panelAlt[2], T.c.panelAlt[3], 0.7)
          if r.line and opts.enter then opts.enter(r.line, r) end
        end)
        r:SetScript("OnLeave", function()
          r.bg:SetTexture(0, 0, 0, 0)
          GameTooltip:Hide()
          if r.line and opts.leave then opts.leave(r.line, r) end
        end)
        r:EnableMouseWheel(true)
        r:SetScript("OnMouseWheel", function() L:Scroll(arg1 > 0 and -3 or 3) end)
        self.rows[i] = r
      end
      r:ClearAllPoints()
      r:SetPoint("TOPLEFT", self, "TOPLEFT", 0, -(i - 1) * self.lineH)
      r:SetPoint("RIGHT", self, "RIGHT", -6, 0)
    end
    self.built = want
  end

  function L:Redraw()
    local want = self:Visible()
    if self.built ~= want then self:Build() end
    local total = getn(self.lines)
    local maxOff = total - want
    if maxOff < 0 then maxOff = 0 end
    if self.offset > maxOff then self.offset = maxOff end
    if self.offset < 0 then self.offset = 0 end
    for i = 1, want do
      local r = self.rows[i]
      local line = self.lines[self.offset + i]
      r.line = line
      if line then
        r:Show()
        opts.draw(r, line, self.offset + i)
      else
        r:Hide()
      end
    end
    for i = want + 1, getn(self.rows) do self.rows[i]:Hide() end
    -- scroll bar
    if total > want then
      local h = self:GetHeight()
      local th = math.max(14, h * want / total)
      local pos = (maxOff > 0) and (self.offset / maxOff) or 0
      self.thumb:ClearAllPoints()
      self.thumb:SetHeight(th)
      self.thumb:SetPoint("TOPRIGHT", self, "TOPRIGHT", 0, -pos * (h - th))
      self.thumb:Show()
      self.bar:Show()
    else
      self.thumb:Hide()
      self.bar:Hide()
    end
  end

  function L:SetLines(lines, keepOffset)
    self.lines = lines
    if not keepOffset then self.offset = 0 end
    self:Redraw()
  end

  function L:Scroll(delta)
    self.offset = self.offset + delta
    self:Redraw()
  end

  L:SetScript("OnSizeChanged", function() L:Redraw() end)
  return L
end

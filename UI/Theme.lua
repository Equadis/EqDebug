-- EqDebug: visual constants. Flat dark surfaces, 1 px borders, no gradients.
-- The palette follows EqUpdater (navy surfaces, white text, gold selection).

local E = EqDebug
local T = {}
E.Theme = T

T.ICON_PATH = "Interface\\AddOns\\EqDebug\\Assets\\Icons\\"
T.WHITE = "Interface\\Buttons\\WHITE8X8"
T.FONT = "Fonts\\FRIZQT__.TTF"

local function Rgb(hex)
  return {
    tonumber(string.sub(hex, 1, 2), 16) / 255,
    tonumber(string.sub(hex, 3, 4), 16) / 255,
    tonumber(string.sub(hex, 5, 6), 16) / 255,
  }
end
T.Rgb = Rgb

T.c = {
  bg = Rgb("06132d"),         -- window
  panel = Rgb("081a35"),      -- sections
  panelAlt = Rgb("0b2142"),   -- hovered or alternate row
  border = Rgb("18385f"),
  borderHover = Rgb("54739b"),
  fg = Rgb("ffffff"),
  dim = Rgb("8a96ad"),
  disabled = Rgb("738199"),
  accent = Rgb("d4b43c"),     -- selection, recording state
  info = Rgb("4ea1ff"),
  green = Rgb("35c45a"),
  amber = Rgb("e8a735"),
  red = Rgb("e5484d"),
}

-- severity 0 green, 1 amber, 2 red
function T.severity(sev)
  if sev >= 2 then return T.c.red end
  if sev == 1 then return T.c.amber end
  return T.c.green
end

T.CONF = {
  measured = { "Measured", "Direct readings from the client." },
  likely = { "Likely", "Supported by measurements but not proven." },
  inconclusive = { "Inconclusive", "A pattern with too little evidence." },
}

T.MODE_INFO = {
  monitor = {
    name = "Monitor",
    text = "Frame time, latency, total Lua memory, incidents and errors.\nOverhead: very low. Suitable for normal play.\nNames no contributors.",
  },
  profile = {
    name = "Profile",
    text = "Adds per-addon CPU and memory, allocation tracking and message counts.\nOverhead: low to moderate. CPU times need ClassicAPI and scriptProfile (a reload).",
  },
  deep = {
    name = "Deep Scan",
    text = "Adds frame, event and function attribution and allocation per script.\nOverhead: moderate to high. Needs ClassicAPI. Script hooks stay installed until reload (they do nothing when Deep Scan is off).",
  },
}

function T.hex(c)
  return string.format("|cff%02x%02x%02x", math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5), math.floor(c[3] * 255 + 0.5))
end

function T.icon(name)
  return T.ICON_PATH .. name
end

-- apply the flat backdrop
function T.backdrop(f, bg, border)
  f:SetBackdrop({
    bgFile = T.WHITE, edgeFile = T.WHITE, tile = false, tileSize = 0, edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
  })
  bg = bg or T.c.panel
  border = border or T.c.border
  f:SetBackdropColor(bg[1], bg[2], bg[3], 1)
  f:SetBackdropBorderColor(border[1], border[2], border[3], 1)
end

function T.setColor(tex, c, a)
  tex:SetTexture(c[1], c[2], c[3], a or 1)
end

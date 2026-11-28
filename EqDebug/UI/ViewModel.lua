-- EqDebug: results view model. Pure: filtering, searching, sorting and the
-- flattening of expandable rows into display lines. The window only draws what
-- this returns, so the same code is tested without a game client.

local E = EqDebug
local U = E.Util
local VM = {}
E.ViewModel = VM

local getn = table.getn

VM.SORTS = {
  { "severity", "Severity and impact" },
  { "impact", "Impact" },
  { "source", "Source" },
  { "issue", "Issue" },
  { "trend", "Trend" },
}
VM.SCOPES = { { "all", "All sources" }, { "addon", "Addons" }, { "game", "Game UI (FrameXML)" }, { "library", "Shared libraries" }, { "self", "EqDebug itself" } }
VM.COMBAT = { { "any", "Any time" }, { "combat", "In combat" }, { "ooc", "Out of combat" } }
VM.PERIODS = { { 0, "Whole recording" }, { 60, "Last minute" }, { 300, "Last 5 minutes" }, { 900, "Last 15 minutes" }, { 1800, "Last 30 minutes" }, { 3600, "Last hour" } }
VM.SEVERITIES = { { -1, "Any severity" }, { 0, "Info and above" }, { 1, "Warning and above" }, { 2, "Critical only" } }

function VM.defaultFilter()
  return {
    text = "", category = "all", minSeverity = -1, sort = "severity", desc = true,
    combat = "any", scope = "all", addon = nil, period = 0, incident = nil, findingsOnly = false,
  }
end

local function Lower(s) return string.lower(s or "") end

-- terms: "foo bar addon:x sev:red" -> plain words and tokens
local function ParseSearch(text)
  local words, addon, sev, cat = {}, nil, nil, nil
  local parts = U.split(Lower(U.trim(text or "")), " ")
  for i = 1, getn(parts) do
    local w = parts[i]
    if w ~= "" then
      local a, b, val = string.find(w, "^addon:(.+)$")
      local c, d, v2 = string.find(w, "^sev:(.+)$")
      local e, f, v3 = string.find(w, "^cat:(.+)$")
      if a then addon = val
      elseif c then sev = v2
      elseif e then cat = v3
      else words[getn(words) + 1] = w end
    end
  end
  return words, addon, sev, cat
end
VM.ParseSearch = ParseSearch

local SEV_WORDS = { green = 0, info = 0, amber = 1, warning = 1, red = 2, critical = 2 }

local function Matches(r, f, words, tAddon, tSev, tCat, now)
  if f.category ~= "all" and r.category ~= f.category then return false end
  if f.minSeverity >= 0 and r.severity < f.minSeverity then return false end
  if f.findingsOnly and r.severity < 1 then return false end
  if f.scope ~= "all" and r.scope ~= f.scope then return false end
  if f.combat == "combat" and r.combat == false then return false end
  if f.combat == "ooc" and r.combat == true then return false end
  if f.addon and r.source ~= f.addon then return false end
  if f.incident then
    local hit = false
    for i = 1, getn(r.incidents) do if r.incidents[i] == f.incident then hit = true end end
    if not hit then return false end
  end
  if f.period and f.period > 0 and r.t and now then
    if r.t < now - f.period then return false end
  end
  if tAddon and not string.find(Lower(r.source), tAddon, 1, true) then return false end
  if tSev and SEV_WORDS[tSev] ~= nil and r.severity ~= SEV_WORDS[tSev] then return false end
  if tCat and not string.find(Lower(r.category), tCat, 1, true) then return false end
  if getn(words) > 0 then
    local hay = Lower(r.source) .. " " .. Lower(r.issue) .. " " .. Lower(r.id) .. " " .. Lower(r.category)
    for i = 1, getn(words) do
      if not string.find(hay, words[i], 1, true) then return false end
    end
  end
  return true
end

local function Comparator(f)
  local key, desc = f.sort, f.desc
  return function(a, b)
    local c = 0
    if key == "severity" then
      if a.severity ~= b.severity then c = (a.severity > b.severity) and 1 or -1
      elseif a.score ~= b.score then c = (a.score > b.score) and 1 or -1 end
    elseif key == "impact" then
      local x, y = a.impact or -1, b.impact or -1
      if x ~= y then c = (x > y) and 1 or -1 end
    elseif key == "trend" then
      local x, y = a.trend or 0, b.trend or 0
      if x ~= y then c = (x > y) and 1 or -1 end
    else
      local x, y = Lower(a[key]), Lower(b[key])
      if x ~= y then c = (x > y) and 1 or -1 end
    end
    if c == 0 then return a.id < b.id end
    if desc then return c > 0 end
    return c < 0
  end
end

-- returns a new array of the matching rows, sorted. `now` is session seconds
-- (used by the period filter).
function VM.Apply(rows, f, now)
  local words, tAddon, tSev, tCat = ParseSearch(f.text)
  local out = {}
  for i = 1, getn(rows) do
    local r = rows[i]
    if Matches(r, f, words, tAddon, tSev, tCat, now) then out[getn(out) + 1] = r end
  end
  table.sort(out, Comparator(f))
  return out
end

-- word wrap by character count
function VM.Wrap(text, width, out)
  out = out or {}
  text = text or ""
  while string.len(text) > width do
    local cut = width
    -- break at the last space inside the width
    local i = width
    while i > width * 0.5 and string.sub(text, i, i) ~= " " do i = i - 1 end
    if string.sub(text, i, i) == " " then cut = i end
    out[getn(out) + 1] = U.trim(string.sub(text, 1, cut))
    text = U.trim(string.sub(text, cut + 1))
  end
  if text ~= "" then out[getn(out) + 1] = text end
  return out
end

-- Rows plus the detail lines of expanded rows, as one flat array for a
-- virtualised list. expanded[row.id] = true marks an open row.
function VM.Flatten(rows, expanded, width)
  local lines = {}
  for i = 1, getn(rows) do
    local r = rows[i]
    lines[getn(lines) + 1] = { kind = "row", row = r }
    if expanded[r.id] then
      for q = 1, getn(r.evidence) do
        local wrapped = VM.Wrap(r.evidence[q], width)
        for w = 1, getn(wrapped) do
          lines[getn(lines) + 1] = { kind = "text", text = wrapped[w], row = r, first = (w == 1) }
        end
      end
      lines[getn(lines) + 1] = { kind = "conf", row = r }
      if r.action and r.action ~= "None." then
        local wrapped = VM.Wrap("Next: " .. r.action, width)
        for w = 1, getn(wrapped) do
          lines[getn(lines) + 1] = { kind = "action", text = wrapped[w], row = r }
        end
      end
    end
  end
  return lines
end

-- distinct sources in the rows, most severe first, for the addon filter menu
function VM.Sources(rows, limit)
  local seen, list = {}, {}
  for i = 1, getn(rows) do
    local r = rows[i]
    local e = seen[r.source]
    if not e then
      e = { name = r.source, sev = r.severity, n = 0 }
      seen[r.source] = e
      list[getn(list) + 1] = e
    end
    e.n = e.n + 1
    if r.severity > e.sev then e.sev = r.severity end
  end
  table.sort(list, function(a, b)
    if a.sev ~= b.sev then return a.sev > b.sev end
    if a.n ~= b.n then return a.n > b.n end
    return a.name < b.name
  end)
  for i = (limit or 18) + 1, getn(list) do list[i] = nil end
  return list
end

-- scrolling: clamp an offset so the window of `visible` lines stays in range
function VM.ClampOffset(offset, total, visible)
  local maxOff = total - visible
  if maxOff < 0 then maxOff = 0 end
  if offset < 0 then return 0 end
  if offset > maxOff then return maxOff end
  return offset
end

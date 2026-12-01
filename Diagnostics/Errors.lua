-- EqDebug: Lua error monitoring.
--
-- Errors are deduplicated by their sanitised message, the number of distinct
-- errors is capped, and the handler chains to whatever handler was installed
-- before it so other error addons keep working. A re-entry guard stops an
-- error inside the handler from recursing.

local E = EqDebug
local U = E.Util
local Errors = {}
E.Errors = Errors

function Errors.defaults()
  return { cap = 100, stackLines = 6, msgLen = 300, stackLen = 600, spamPerMin = 30 }
end

local Store = {}
Store.__index = Store

function Errors.new(cfg)
  local s = setmetatable({}, Store)
  s.cfg = cfg or Errors.defaults()
  s:reset()
  return s
end

function Store:reset()
  self.list = {}       -- entries in first-seen order
  self.byKey = {}
  self.total = 0       -- every occurrence, including those past the cap
  self.overflow = 0    -- occurrences of messages that did not fit
  self.distinctDropped = 0
end

-- now: session seconds; wall: time() or nil; incidentIndex: index of an open
-- or recent incident, or nil
function Store:record(msg, stack, now, wall, incidentIndex)
  self.total = self.total + 1
  local clean = U.sanitize(msg or "", self.cfg.msgLen) or ""
  local e = self.byKey[clean]
  if not e then
    if table.getn(self.list) >= self.cfg.cap then
      self.overflow = self.overflow + 1
      self.distinctDropped = self.distinctDropped + 1
      return nil
    end
    e = {
      msg = clean, count = 0, first = now, last = now, firstWall = wall, lastWall = wall,
      addon = U.addonFromText(msg) or U.addonFromText(stack),
      stack = stack and U.sanitize(stack, self.cfg.stackLen) or nil,
      incidents = {},
    }
    self.byKey[clean] = e
    table.insert(self.list, e)
  end
  e.count = e.count + 1
  e.last = now
  e.lastWall = wall
  if incidentIndex then
    local inc = e.incidents
    local n = table.getn(inc)
    if n < 5 and inc[n] ~= incidentIndex then inc[n + 1] = incidentIndex end
  end
  return e
end

-- errors that repeat fast enough to cost frame time themselves
function Store:spammers()
  local out = {}
  for i = 1, table.getn(self.list) do
    local e = self.list[i]
    local span = e.last - e.first
    if e.count >= 10 then
      local perMin = span >= 1 and (e.count / span * 60) or (e.count * 60)
      e.perMin = perMin
      if perMin >= self.cfg.spamPerMin then out[table.getn(out) + 1] = e end
    end
  end
  return out
end

function Store:export(limit)
  local out = {}
  for i = 1, math.min(table.getn(self.list), limit or 100) do
    local e = self.list[i]
    out[i] = {
      msg = e.msg, count = e.count, first = U.round(e.first, 1), last = U.round(e.last, 1),
      firstWall = e.firstWall, lastWall = e.lastWall, addon = e.addon, stack = e.stack,
      incidents = e.incidents,
    }
  end
  return out
end

-- [[ the game-side handler ]]

local installed = false
local active = false
local busy = false
local previous = nil
local sink = nil          -- function(msg, stack)

function Errors.Install(onError)
  sink = onError
  active = true
  if installed then return false end
  if type(seterrorhandler) ~= "function" or type(geterrorhandler) ~= "function" then return false end
  installed = true
  previous = geterrorhandler()
  seterrorhandler(function(msg)
    if active and not busy then
      busy = true
      local stack = nil
      if type(debugstack) == "function" then
        local ok, s = pcall(debugstack, 2, Errors.defaults().stackLines, 0)
        if ok then stack = s end
      end
      pcall(sink, msg, stack)
      busy = false
    end
    if previous then return previous(msg) end
  end)
  return true
end

-- The handler stays in the chain (another addon may sit above it), but does no
-- work while inactive.
function Errors.Disable()
  active = false
end

function Errors.IsInstalled()
  return installed
end

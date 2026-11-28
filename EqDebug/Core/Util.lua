-- EqDebug: pure helpers. Nothing here touches the game, so the test suite
-- drives every function directly. Lua 5.0 dialect (see Compat.lua).

local E = EqDebug
local U = {}
E.Util = U

local getn, tinsert, tsort = table.getn, table.insert, table.sort
local floor, abs = math.floor, math.abs
local sfind, ssub, sgsub, sformat, slower = string.find, string.sub, string.gsub, string.format, string.lower

U.getn = getn

function U.clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

function U.round(v, places)
  local m = 1
  if places and places > 0 then m = 10 ^ places end
  if v >= 0 then return floor(v * m + 0.5) / m end
  return -floor(-v * m + 0.5) / m
end

function U.mod(a, b)
  return a - floor(a / b) * b
end

-- [[ strings ]]

function U.split(s, sep)
  local out = {}
  if not s then return out end
  local from = 1
  while true do
    local a, b = sfind(s, sep, from, true)
    if not a then
      tinsert(out, ssub(s, from))
      break
    end
    tinsert(out, ssub(s, from, a - 1))
    from = b + 1
  end
  return out
end

function U.trim(s)
  s = sgsub(s, "^%s+", "")
  s = sgsub(s, "%s+$", "")
  return s
end

function U.startswith(s, p)
  return ssub(s, 1, string.len(p)) == p
end

-- [[ formatting: every function returns "n/a" for nil, never zero ]]

function U.ms(v)
  if v == nil then return "n/a" end
  if v >= 10000 then return sformat("%.1f s", v / 1000) end
  if v >= 100 then return sformat("%.0f ms", v) end
  if v >= 1 then return sformat("%.1f ms", v) end
  return sformat("%.3f ms", v)
end

function U.kb(v)
  if v == nil then return "n/a" end
  if abs(v) >= 1024 then return sformat("%.1f MB", v / 1024) end
  return sformat("%.0f KB", v)
end

function U.kbRate(v)
  if v == nil then return "n/a" end
  if abs(v) >= 1024 then return sformat("%.2f MB/s", v / 1024) end
  return sformat("%.1f KB/s", v)
end

function U.fps(v)
  if v == nil then return "n/a" end
  return sformat("%.0f", v)
end

function U.pct(v)
  if v == nil then return "n/a" end
  return sformat("%.1f%%", v)
end

function U.duration(sec)
  if sec == nil then return "n/a" end
  sec = floor(sec)
  if sec < 60 then return sec .. "s" end
  if sec < 3600 then return floor(sec / 60) .. "m " .. U.mod(sec, 60) .. "s" end
  return floor(sec / 3600) .. "h " .. floor(U.mod(sec, 3600) / 60) .. "m"
end

function U.clock(sec)
  -- mm:ss session time
  if sec == nil then return "--:--" end
  sec = floor(sec)
  return sformat("%02d:%02d", floor(sec / 60), U.mod(sec, 60))
end

-- [[ statistics over plain arrays ]]

local function Sorted(list, n)
  local c = {}
  for i = 1, n or getn(list) do c[i] = list[i] end
  tsort(c)
  return c
end

function U.percentile(list, p, n)
  n = n or getn(list)
  if n == 0 then return nil end
  local c = Sorted(list, n)
  if n == 1 then return c[1] end
  local pos = (n - 1) * p + 1
  local lo = floor(pos)
  local hi = lo + 1
  if hi > n then return c[n] end
  local f = pos - lo
  return c[lo] + (c[hi] - c[lo]) * f
end

function U.median(list, n)
  return U.percentile(list, 0.5, n)
end

function U.stats(list, n)
  n = n or getn(list)
  if n == 0 then return nil end
  local mn, mx, sum = list[1], list[1], 0
  for i = 1, n do
    local v = list[i]
    if v < mn then mn = v end
    if v > mx then mx = v end
    sum = sum + v
  end
  local avg = sum / n
  local var = 0
  for i = 1, n do
    local d = list[i] - avg
    var = var + d * d
  end
  return { n = n, min = mn, max = mx, avg = avg, sd = math.sqrt(var / n) }
end

-- least squares line through (x, y): slope, intercept, r2
function U.linreg(xs, ys, n)
  n = n or getn(xs)
  if n < 2 then return nil end
  local sx, sy, sxx, sxy, syy = 0, 0, 0, 0, 0
  for i = 1, n do
    local x, y = xs[i], ys[i]
    sx = sx + x
    sy = sy + y
    sxx = sxx + x * x
    sxy = sxy + x * y
    syy = syy + y * y
  end
  local den = n * sxx - sx * sx
  if den == 0 then return 0, sy / n, 0 end
  local slope = (n * sxy - sx * sy) / den
  local icpt = (sy - slope * sx) / n
  local dy = n * syy - sy * sy
  local r2 = 0
  if dy > 0 then
    local r = (n * sxy - sx * sy) / math.sqrt(den * dy)
    r2 = r * r
  end
  return slope, icpt, r2
end

-- [[ bounded ring buffer of values; no allocation after construction ]]

local Ring = {}
Ring.__index = Ring
U.Ring = Ring

function Ring.new(cap)
  return setmetatable({ cap = cap, n = 0, head = 0, buf = {} }, Ring)
end

function Ring:push(v)
  local h = self.head + 1
  if h > self.cap then h = 1 end
  self.head = h
  self.buf[h] = v
  if self.n < self.cap then self.n = self.n + 1 end
end

-- i = 1 is the oldest value
function Ring:get(i)
  if i < 1 or i > self.n then return nil end
  local idx = self.head - self.n + i
  if idx < 1 then idx = idx + self.cap end
  return self.buf[idx]
end

function Ring:last()
  if self.n == 0 then return nil end
  return self.buf[self.head]
end

function Ring:clear()
  self.n = 0
  self.head = 0
end

function Ring:toArray(out)
  out = out or {}
  for i = 1, self.n do out[i] = self:get(i) end
  U.truncate(out, self.n)
  return out
end

-- [[ privacy: sanitise text before it is stored or exported ]]

-- Removes install paths, user names, chat link targets and anything that looks
-- like a credential. Applied to every error message and stack trace.
function U.sanitize(s, maxLen)
  if s == nil then return nil end
  s = tostring(s)
  -- keep the addon name of an AddOns path, drop everything before it
  s = sgsub(s, "[%a]:[\\/][^%s\"']-[\\/]([Ii]nterface[\\/][Aa]dd[Oo]ns[\\/])", "%1")
  s = sgsub(s, "[Ii]nterface[\\/][Aa]dd[Oo]ns[\\/]", "AddOns\\")
  -- windows and unix home directories
  s = sgsub(s, "[%a]:[\\/][Uu]sers[\\/][^\\/%s\"']+", "<home>")
  s = sgsub(s, "[Uu]sers[\\/][^\\/%s\"']+", "Users\\<user>")
  s = sgsub(s, "/home/[^/%s\"']+", "/home/<user>")
  -- chat hyperlinks: |Hplayer:Name:...|h[Name]|h
  s = sgsub(s, "|H[Pp]layer[^|]*|h%[[^%]]*%]|h", "[player]")
  s = sgsub(s, "|H[Pp]layer[^|]*|h", "|Hplayer:<redacted>|h")
  -- credentials and tokens in key=value or key: value form
  local keys = { "password", "passwd", "pass", "token", "secret", "apikey", "api_key", "auth", "session", "cookie", "login" }
  for i = 1, getn(keys) do
    local k = keys[i]
    local lower = slower(s)
    local from = 1
    while true do
      local a, b = sfind(lower, k .. "[%w_]*%s*[=:]%s*[^%s,;\"']+", from)
      if not a then break end
      local eq = sfind(lower, "[=:]", a)
      s = ssub(s, 1, eq) .. "<redacted>" .. ssub(s, b + 1)
      lower = slower(s)
      from = eq + 11
    end
  end
  if maxLen and string.len(s) > maxLen then s = ssub(s, 1, maxLen) .. "..." end
  return s
end

-- The addon an error or call stack belongs to, from an AddOns path.
function U.addonFromText(s)
  if not s then return nil end
  local a, b, name = sfind(s, "[Aa]dd[Oo]ns[\\/]([^\\/:%s]+)[\\/]")
  if a then return name end
  return nil
end

-- [[ table helpers ]]

-- Cut an array down to n items. Lua 5.0 keeps a table's length apart from its
-- keys, so setting the tail to nil leaves table.getn too large; table.remove
-- keeps it right on every client.
function U.truncate(t, n)
  while getn(t) > n do table.remove(t) end
  return t
end

function U.wipe(t)
  for k in pairs(t) do t[k] = nil end
  return t
end

function U.copy(t)
  if type(t) ~= "table" then return t end
  local c = {}
  for k, v in pairs(t) do c[k] = U.copy(v) end
  return c
end

-- number of keys in a hash
function U.count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

-- sorted list of keys of a hash; used for deterministic output
function U.keys(t)
  local out = {}
  for k in pairs(t) do tinsert(out, k) end
  tsort(out, function(a, b) return tostring(a) < tostring(b) end)
  return out
end

-- Keep a value exportable: numbers must be finite.
function U.finite(v)
  if type(v) ~= "number" then return v end
  if v ~= v or v == 1 / 0 or v == -1 / 0 then return nil end
  return v
end

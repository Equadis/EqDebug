-- EqDebug: addon message counters.
--
-- Counts SendAddonMessage calls and their approximate size per sending addon.
-- Message contents are never read into storage: only the length of the text is
-- added to a counter. The wrapper is installed once and costs nothing when
-- counting is off. It sends no traffic of its own.

local E = EqDebug
local U = E.Util
local M = {}
E.Messages = M

local enabled = false
local installed = false
local original = nil

local function Sender()
  -- the addon on the call stack, from the file path; nil if unknown
  if type(debugstack) ~= "function" then return nil end
  local stack = debugstack(3, 3, 0)
  return U.addonFromText(stack)
end

function M.Enable(on)
  enabled = on and true or false
  if not enabled or installed then return end
  if type(SendAddonMessage) ~= "function" then return end
  installed = true
  original = SendAddonMessage
  SendAddonMessage = function(prefix, text, chatType, target)
    if enabled then
      local s = E.Core and E.Core.session
      if s then
        local who = Sender() or "unknown"
        local n = 0
        if prefix then n = n + string.len(prefix) end
        if text then n = n + string.len(text) end
        s.net:count(who, n)
        local a = s.addons[who]
        if a then
          a.msgs = a.msgs + 1
          a.bytes = a.bytes + n
        end
      end
    end
    return original(prefix, text, chatType, target)
  end
end

function M.Installed() return installed end

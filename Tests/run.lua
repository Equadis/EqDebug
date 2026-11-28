-- EqDebug test runner.   luajit Tests/run.lua [filter]
-- Runs every Tests/lua/test_*.lua. A test file returns function(t) and registers
-- cases with t.case(name, fn). A failing assert reports the case and continues.

local filter = arg and arg[1]
local files = {
  "test_compat", "test_spikes", "test_cpu", "test_memory", "test_network", "test_errors", "test_profiler",
  "test_store", "test_model", "test_report", "test_ui", "test_scenarios", "test_compare",
}

local T = { cases = {}, passed = 0, failed = 0, failures = {} }
local current = nil

function T.case(name, fn)
  T.cases[#T.cases + 1] = { file = current, name = name, fn = fn }
end

function T.eq(a, b, msg)
  if a ~= b then error((msg or "values differ") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
function T.ok(v, msg) if not v then error(msg or "expected true", 2) end end
function T.no(v, msg) if v then error(msg or "expected false/nil", 2) end end
function T.near(a, b, tol, msg)
  if a == nil or math.abs(a - b) > (tol or 1e-6) then
    error((msg or "not near") .. ": expected " .. tostring(b) .. " +/- " .. tostring(tol) .. ", got " .. tostring(a), 2)
  end
end
function T.has(list, pred, msg)
  for _, v in ipairs(list) do if pred(v) then return v end end
  error(msg or "no matching element", 2)
end
function T.none(list, pred, msg)
  for _, v in ipairs(list) do if pred(v) then error(msg or "unexpected matching element", 2) end end
end

for _, f in ipairs(files) do
  current = f
  local chunk, err = loadfile("Tests/lua/" .. f .. ".lua")
  if not chunk then error(err) end
  chunk()(T)
end

local started = os.clock()
for _, c in ipairs(T.cases) do
  if not filter or c.file:find(filter, 1, true) or c.name:find(filter, 1, true) then
    local ok, err = pcall(c.fn)
    if ok then
      T.passed = T.passed + 1
    else
      T.failed = T.failed + 1
      T.failures[#T.failures + 1] = c.file .. " / " .. c.name .. "\n    " .. tostring(err)
    end
  end
end

for _, f in ipairs(T.failures) do print("FAIL " .. f) end
print(string.format("%d passed, %d failed in %.2fs", T.passed, T.failed, os.clock() - started))
os.exit(T.failed == 0 and 0 or 1)

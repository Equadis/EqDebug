-- Loads the addon in TOC order into the mocked client.

local Mock = dofile("Tests/mock_wow.lua")
local H = { Mock = Mock }

local function TocFiles(path)
  local files = {}
  for line in io.lines(path) do
    line = line:gsub("\r", "")
    if line ~= "" and not line:find("^##") then
      files[#files + 1] = (line:gsub("\\", "/"))
    end
  end
  return files
end

H.toc = TocFiles("EqDebug/EqDebug.toc")

-- opts: classic, profiler, scriptProfile, addons, skip (set of files not to load), db
function H.boot(opts)
  opts = opts or {}
  Mock.reset(opts)
  Mock.install()
  EqDebugDB = opts.db
  for _, f in ipairs(H.toc) do
    if not (opts.skip and opts.skip[f]) then
      local chunk, err = loadfile("EqDebug/" .. f)
      if not chunk then error(err) end
      chunk()
    end
  end
  Mock.fire("ADDON_LOADED", "EqDebug")
  return EqDebug
end

-- Load only the pure modules (no frames, no game calls at load).
function H.pure(files)
  Mock.reset({})
  Mock.install()
  for _, f in ipairs(files) do
    local chunk, err = loadfile("EqDebug/" .. f)
    if not chunk then error(err) end
    chunk()
  end
  return EqDebug
end

H.PURE = {
  "Compatibility/Compat.lua", "Core/Util.lua", "Core/Session.lua", "Storage/Series.lua", "Diagnostics/Spikes.lua",
  "Diagnostics/Memory.lua", "Diagnostics/Cpu.lua", "Diagnostics/Network.lua", "Diagnostics/Errors.lua",
  "Storage/Store.lua", "Diagnostics/Model.lua", "Diagnostics/Compare.lua", "Export/Report.lua",
  "UI/ViewModel.lua", "UI/GraphData.lua",
}

return H

-- Which savers there are, and where each one lives. A saver is found, in this order, in the
-- `savers` option, in the `dir` option's directory, and among the ones that ship here.
local Options = require("screensaver.options")
local Platform = require("screensaver.platform")

local M = {}

-- The savers that ship with the plugin, one file each.
M.builtin_dir = Platform.directory(debug.getinfo(1, "S").source) .. "savers"
M.builtin = { "dvd", "fire", "life", "matrix", "pipes", "starfield" }

---@class ScreensaverSaver
---@field name string
---@field title string
---@field source "option"|"dir"|"builtin"
---@field path? string A Lua saver's file.
---@field pause_file? boolean Accepts SCREENSAVER_PAUSE_FILE.
---@field command? string[] Any other program, and its arguments.

---@param path string
---@return boolean
local function readable(path)
  local file = io.open(path, "r")
  if file then
    file:close()
    return true
  end
  return false
end

---Find a saver by name.
---@param options ScreensaverOptions
---@param name string
---@return ScreensaverSaver? saver
---@return string? error
function M.find(options, name)
  if not Options.is_name(name) then
    return nil, '"' .. tostring(name) .. "\" isn't a saver's name"
  end
  local entry = options.savers[name]
  if entry == false then
    return nil, 'The "' .. name .. '" saver is turned off'
  end
  if type(entry) == "string" then
    return { name = name, title = name, source = "option", path = Options.expand(entry) }
  end
  if type(entry) == "table" then
    return {
      name = name,
      title = entry.title or name,
      source = "option",
      path = entry.path and Options.expand(entry.path) or nil,
      command = entry.command,
      pause_file = entry.pause_file,
    }
  end
  if options.dir and readable(options.dir .. "/" .. name .. ".lua") then
    return { name = name, title = name, source = "dir", path = options.dir .. "/" .. name .. ".lua" }
  end
  if readable(M.builtin_dir .. "/" .. name .. ".lua") then
    return { name = name, title = name, source = "builtin", path = M.builtin_dir .. "/" .. name .. ".lua" }
  end
  return nil, 'There is no saver named "' .. name .. '"'
end

---The files in a directory, one per line.
---@param dir string
---@param exec ScreensaverExec
---@return string
local function listing(dir, exec)
  local argv, opts = { "/bin/ls", "-1", dir }, { timeout = 5, stderr = false }
  if Platform.windows then
    -- `dir` is part of cmd. cmd gives characters like & and % in its own line a meaning, so the
    -- path comes from a variable, which it fills in after it has read the line.
    argv = { os.getenv("ComSpec") or "cmd.exe", "/d", "/v:on", "/c", "dir", "/b", "/a:-d", "!SCREENSAVER_DIR!" }
    opts.env = { SCREENSAVER_DIR = '"' .. dir:gsub("/", "\\") .. '"', DIRCMD = false }
  end
  local result = exec(argv, opts)
  return result and result.ok and result.stdout or ""
end

---Every saver's name, in order. Lists the `dir` directory, so it runs a command: call it from
---an action or a script, not while the config loads.
---@param options ScreensaverOptions
---@param exec ScreensaverExec `rex.exec`.
---@return string[]
function M.names(options, exec)
  local seen = {}
  for _, name in ipairs(M.builtin) do
    seen[name] = true
  end
  if options.dir then
    for file in listing(options.dir, exec):gmatch("[^\r\n]+") do
      local name = file:match("^(.+)%.lua$")
      if name and Options.is_name(name) then
        seen[name] = true
      end
    end
  end
  for name, entry in pairs(options.savers) do
    seen[name] = entry ~= false or nil
  end
  local names = {}
  for name in pairs(seen) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

---The saver to start now, going by the `saver` option.
---@param options ScreensaverOptions
---@param exec ScreensaverExec `rex.exec`.
---@param random fun(count: integer): integer `math.random`.
---@return string? name
function M.choose(options, exec, random)
  local wanted = options.saver
  if type(wanted) == "table" then
    return wanted[random(#wanted)]
  end
  if wanted == "random" then
    local names = M.names(options, exec)
    return names[random(#names)]
  end
  return wanted
end

---The saver to start now in a session on another host. A command saver may not be installed
---there, so it stands aside for one written in Lua, which can be sent.
---@param options ScreensaverOptions
---@param exec ScreensaverExec `rex.exec`.
---@param random fun(count: integer): integer `math.random`.
---@return string name
function M.choose_portable(options, exec, random)
  local wanted = options.saver
  local names
  if wanted == "random" then
    names = M.names(options, exec)
  else
    names = type(wanted) == "table" and wanted or { wanted }
  end
  local portable = {}
  for _, name in ipairs(names) do
    local saver = M.find(options, name)
    if saver and saver.path then
      portable[#portable + 1] = name
    end
  end
  return #portable > 0 and portable[random(#portable)] or M.builtin[1]
end

return M

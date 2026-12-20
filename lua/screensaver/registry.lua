-- Which savers there are, and where each one lives. A saver is found, in this order, in the
-- `savers` option, in the `dir` option's directory, and among the ones that ship here.
local Options = require("screensaver.options")

local M = {}

local here = debug.getinfo(1, "S").source:gsub("^@", "")
-- The savers that ship with the plugin, one file each.
M.builtin_dir = here:gsub("[^/]+$", "") .. "savers"
M.builtin = { "dvd", "fire", "life", "matrix", "pipes", "starfield" }

---@class ScreensaverSaver
---@field name string
---@field title string
---@field source "option"|"dir"|"builtin"
---@field path? string A Lua saver's file.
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
    local result = exec({ "/bin/ls", "-1", options.dir }, { timeout = 5, stderr = false })
    if result and result.ok then
      for file in (result.stdout or ""):gmatch("[^\n]+") do
        local name = file:match("^(.+)%.lua$")
        if name and Options.is_name(name) then
          seen[name] = true
        end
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

return M

-- Packs a saver and everything that runs it into one script, for a session on another host. This
-- plugin's files aren't there, but Rex is, so the script travels with the pane that runs it.
local Platform = require("screensaver.platform")

local M = {}

local here = Platform.directory(debug.getinfo(1, "S").source)

-- What run.lua requires, and what a saver may.
M.modules = { "input", "kit", "layout", "leave", "options", "platform", "registry", "screen", "tty" }

-- The script goes in environment variables, SCREENSAVER_CODE_1 and on, since Windows allows a
-- command line of 32,767 characters and a variable as many.
M.VARIABLE = "SCREENSAVER_CODE_"
M.PART_SIZE = 30000

-- Puts the parts together again and runs them. No double quotes, which a command line would
-- have to escape.
M.BOOT = "local code, n = '', 1 "
  .. "while os.getenv('"
  .. M.VARIABLE
  .. "' .. n) do code = code .. os.getenv('"
  .. M.VARIABLE
  .. "' .. n) n = n + 1 end "
  .. "assert(loadstring(code, '=screensaver'))()"

---@param path string
---@return string? text
---@return string? error
local function read(path)
  local file, err = io.open(path, "rb")
  if not file then
    return nil, err
  end
  local text = file:read("*a")
  file:close()
  return (text:gsub("\r\n", "\n"))
end

---One script that plays a saver.
---@param saver_path string
---@return string? code
---@return string? error
function M.build(saver_path)
  -- A mistake in the saver would stop the whole script from loading, and say little about why.
  local ok, err = loadfile(saver_path)
  if not ok then
    return nil, err
  end
  local parts = {}
  local function add(name, path)
    local text
    text, err = read(path)
    if text then
      parts[#parts + 1] = 'package.preload["' .. name .. '"] = function(...)\n' .. text .. "\nend\n"
    end
    return text ~= nil
  end
  for _, name in ipairs(M.modules) do
    if not add("screensaver." .. name, here .. name .. ".lua") then
      return nil, err
    end
  end
  if not add("screensaver.bundled_saver", saver_path) then
    return nil, err
  end
  local run
  run, err = read(here .. "run.lua")
  if not run then
    return nil, err
  end
  parts[#parts + 1] = run
  return table.concat(parts)
end

---Cut a script into pieces that each fit in a variable. A piece ends with a line, so that no
---character is cut in two.
---@param code string
---@return string[]? parts
---@return string? error
function M.split(code)
  local parts = {}
  while #code > M.PART_SIZE do
    local cut = code:sub(1, M.PART_SIZE):match("^.*()\n")
    if not cut then
      return nil, "a line of the saver is too long to send to another host"
    end
    parts[#parts + 1] = code:sub(1, cut)
    code = code:sub(cut + 1)
  end
  parts[#parts + 1] = code
  return parts
end

---The environment that `M.BOOT` runs a saver from.
---@param saver_path string
---@return table<string, string>? env
---@return string? error
function M.env(saver_path)
  local code, err = M.build(saver_path)
  if not code then
    return nil, err
  end
  local parts
  parts, err = M.split(code)
  if not parts then
    return nil, err
  end
  local env = {}
  for index, part in ipairs(parts) do
    env[M.VARIABLE .. index] = part
  end
  return env
end

return M

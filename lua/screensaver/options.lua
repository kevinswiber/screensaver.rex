-- The plugin's options: their defaults, and the checks that turn a typo into a clear error
-- when the config loads. Never calls Rex.
local Platform = require("screensaver.platform")

local M = {}

---Replace a leading ~ with the home directory.
---@param path string
---@return string
function M.expand(path)
  path = Platform.slashes(path)
  if path == "~" or path:sub(1, 2) == "~/" then
    return Platform.home() .. path:sub(2)
  end
  return path
end

-- The kinds of input that can wake a saver.
M.WAKE_KINDS = { "key", "click", "scroll", "move" }

---@class ScreensaverOptions
M.defaults = {
  -- Minutes without a key, click, or pointer move before a saver starts. 0 never starts one.
  idle_minutes = 5,
  -- The saver to start: a name, "random", or a list of names to pick from at random.
  saver = "dvd",
  -- What a saver goes over: "window" for one over the whole window, or "panes" for one over each
  -- pane in it.
  cover = "window",
  -- Where a saver's floating pane sits, as { x, y, width, height } fractions of what it covers.
  bounds = { 0, 0, 1, 1 },
  -- More savers, by name: the path of a Lua saver, { command = { ... } } for any program
  -- that draws in a terminal, { block = "a.block.type" } for a block of a Rex plugin's, or false to
  -- hide one.
  savers = {},
  -- A directory whose *.lua files are savers, named for their files. false for none.
  dir = Platform.config_dir() .. "/screensavers",
  -- What measures idle time: "auto", "mac", "windows", "command", or "none". See idle.lua.
  idle = "auto",
  -- For "command": a program and its arguments that prints the idle time in seconds.
  idle_command = false,
  -- The platform of the Rex apps that idle_command measures, such as "macos". false for any.
  idle_platform = false,
  -- Which sessions get a saver on idle: "attached" for the ones a Rex app has open, or "all".
  sessions = "attached",
  -- Log what the watcher would do when the last app leaves.
  observe_viewers = false,
  -- Give local command savers a renewable pause signal.
  pause_unseen = true,
  -- The other hosts whose sessions get a saver on idle too, by the labels that `rex hosts` lists.
  -- The actions work in any session without this.
  hosts = {},
  -- What wakes a saver: any of "key", "click", "scroll", and "move", which is the pointer moving.
  wake = { "key", "click", "scroll", "move" },
  -- Whether waking one saver wakes them all. false for each to stay up until it is touched itself.
  wake_all = true,
  -- A key that starts the saver, such as "ctrl+cmd+l". false for none.
  key = false,
  -- Whether to run the background watcher that starts savers on idle and closes them when
  -- the person is back. Without it, savers only start from the actions.
  watch = true,
  -- The rex CLI, when the watcher can't find it. false to look in the usual places.
  rex_cli = false,
  -- Where the watcher keeps its token and log.
  state_dir = Platform.state_dir(),
}

---@param message string
local function fail(message)
  error("screensaver: " .. message, 0)
end

---@param value any
---@return boolean
local function is_strings(value)
  if type(value) ~= "table" or #value == 0 then
    return false
  end
  for _, item in ipairs(value) do
    if type(item) ~= "string" then
      return false
    end
  end
  return true
end

---@param list string[]
---@param wanted string
---@return boolean
local function has(list, wanted)
  for _, item in ipairs(list) do
    if item == wanted then
      return true
    end
  end
  return false
end

---Whether every kind of input wakes a saver, so that nobody has to tell them apart.
---@param wake string[] The resolved `wake` option.
---@return boolean
function M.wakes_on_all(wake)
  for _, kind in ipairs(M.WAKE_KINDS) do
    if not has(wake, kind) then
      return false
    end
  end
  return true
end

---Whether a saver's name is one a file and an argument can carry.
---@param name any
---@return boolean
function M.is_name(name)
  return type(name) == "string" and name:find("^[%w_][%w_%-]*$") ~= nil
end

---Whether this is the full name of a Rex block type: three labels or more, with dots between them.
---Whether there is a block of that type is for the server to say, once a saver opens.
---@param value any
---@return boolean
local function is_block_type(value)
  if type(value) ~= "string" then
    return false
  end
  local labels = 0
  for label in (value .. "."):gmatch("([^.]*)%.") do
    if label == "" or label:find("%s") then
      return false
    end
    labels = labels + 1
  end
  return labels >= 3
end

---Whether a table in the `savers` option says what one saver is: a Lua saver's path, a command, or a
---block, and only what goes with that.
---@param saver table
---@return boolean
local function is_entry(saver)
  local path, command, block = saver.path ~= nil, saver.command ~= nil, saver.block ~= nil
  if (path and 1 or 0) + (command and 1 or 0) + (block and 1 or 0) ~= 1 then
    return false
  end
  return (not path or type(saver.path) == "string")
    and (not command or is_strings(saver.command))
    and (not block or is_block_type(saver.block))
    and (saver.options == nil or (block and type(saver.options) == "table"))
    and (saver.pause_file == nil or (command and type(saver.pause_file) == "boolean"))
    and (saver.title == nil or type(saver.title) == "string")
end

local checks = {}

function checks.idle_minutes(value)
  return type(value) == "number" and value >= 0, "a number of minutes, 0 or more"
end

function checks.saver(value)
  if type(value) == "string" then
    return M.is_name(value), "a saver's name"
  end
  if not is_strings(value) then
    return false, "a saver's name or a list of names"
  end
  for _, name in ipairs(value) do
    if not M.is_name(name) then
      return false, "a list of savers' names"
    end
  end
  return true
end

function checks.cover(value)
  return value == "window" or value == "panes", '"window" or "panes"'
end

function checks.bounds(value)
  local expected = "{ x, y, width, height } as fractions of what a saver covers that fit inside it"
  if type(value) ~= "table" or #value ~= 4 then
    return false, expected
  end
  for _, number in ipairs(value) do
    if type(number) ~= "number" then
      return false, expected
    end
  end
  local x, y, width, height = value[1], value[2], value[3], value[4]
  return x >= 0 and y >= 0 and width > 0 and height > 0 and x + width <= 1 and y + height <= 1, expected
end

function checks.savers(value)
  local expected = "a table of name = path, { path = ... }, { command = { ... } }, "
    .. '{ block = "a.block.type", options = { ... } }, or false'
  if type(value) ~= "table" then
    return false, expected
  end
  for name, saver in pairs(value) do
    if not M.is_name(name) then
      return false, expected .. ' ("' .. tostring(name) .. "\" isn't a saver's name)"
    end
    local ok = saver == false or type(saver) == "string"
    if type(saver) == "table" then
      ok = is_entry(saver)
    end
    if not ok then
      return false, expected .. ' (see "' .. name .. '")'
    end
  end
  return true
end

function checks.dir(value)
  return value == false or type(value) == "string", "a directory or false"
end

function checks.idle(value)
  return type(value) == "string" and value ~= "", 'an idle provider\'s name, "auto", or "none"'
end

function checks.idle_command(value)
  return value == false or is_strings(value), "a program and its arguments, as a list"
end

function checks.idle_platform(value)
  return value == false or type(value) == "string", 'a platform such as "macos", or false'
end

function checks.sessions(value)
  return value == "attached" or value == "all", '"attached" or "all"'
end

function checks.hosts(value)
  local expected = "a list of hosts' labels"
  return type(value) == "table" and (next(value) == nil or is_strings(value)), expected
end

function checks.wake(value)
  local expected = '"key", "click", "scroll", or "move", or a list of them'
  if type(value) == "string" then
    value = { value }
  end
  if not is_strings(value) then
    return false, expected
  end
  for _, kind in ipairs(value) do
    if not has(M.WAKE_KINDS, kind) then
      return false, expected
    end
  end
  return true
end

function checks.wake_all(value)
  return type(value) == "boolean", "true or false"
end

function checks.key(value)
  return value == false or (type(value) == "string" and value ~= ""), "a key or false"
end

function checks.watch(value)
  return type(value) == "boolean", "true or false"
end

checks.observe_viewers = checks.watch
checks.pause_unseen = checks.watch

function checks.rex_cli(value)
  return value == false or (type(value) == "string" and value ~= ""), "the path of the rex CLI, or false"
end

function checks.state_dir(value)
  return type(value) == "string" and value ~= "", "a directory"
end

---The options to run with: the defaults, with `opts` over them. Raises a clear error for an
---option that doesn't exist or has the wrong shape. Resolving its own result changes nothing,
---which is how the watcher gets the same options the config loaded.
---@param opts? table
---@return ScreensaverOptions
function M.resolve(opts)
  if opts ~= nil and type(opts) ~= "table" then
    fail("the options must be a table")
  end
  local options = {}
  for key, value in pairs(M.defaults) do
    options[key] = value
  end
  for key, value in pairs(opts or {}) do
    if checks[key] == nil then
      fail('there is no "' .. tostring(key) .. '" option')
    end
    options[key] = value
  end
  for key, check in pairs(checks) do
    local ok, expected = check(options[key])
    if not ok then
      fail("the " .. key .. " option must be " .. expected)
    end
  end
  if options.dir then
    options.dir = M.expand(options.dir)
  end
  if options.rex_cli then
    options.rex_cli = M.expand(options.rex_cli)
  end
  options.state_dir = M.expand(options.state_dir)
  if type(options.wake) == "string" then
    options.wake = { options.wake }
  end
  return options
end

return M

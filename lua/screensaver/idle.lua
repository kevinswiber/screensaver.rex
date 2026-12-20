-- How long the person has been idle. Rex has no idle signal of its own, so each platform
-- answers through a provider, and this file is the only place that knows which platform it is.
--
-- A provider is a table:
--
--   name      what the `idle` option calls it
--   platform  the `info.platform` of the Rex apps whose person this measures, such as "macos",
--             or nil when it could be any of them
--   seconds   a function returning the idle time in seconds, or nil and why not
--   since     the same, counting only the kinds of input it is given, such as { "key", "click" }.
--             Left out when the platform can't tell them apart: then a saver that doesn't wake on
--             every kind only wakes on the input that reaches its own pane.
--
-- To support another platform, add a function to `M.providers` that returns such a table, or
-- nil when it doesn't apply to this machine, and add its name to `M.auto`. Until then, the
-- `idle_command` option covers any machine that has a program which prints its idle time.
local Platform = require("screensaver.platform")
local Token = require("screensaver.token")

local M = {}

---`rex.exec`, or a stand-in for it.
---@alias ScreensaverExec RexExec|fun(argv: string[], opts?: table): table?, string?

---@class ScreensaverIdleProvider
---@field name string
---@field platform? string
---@field seconds fun(): number?, string?
---@field since? fun(kinds: string[]): number?, string?

---The idle time in what `ioreg -c IOHIDSystem` prints: nanoseconds since the last key, click,
---or pointer move on this Mac.
---@param text string
---@return number? seconds
function M.parse_ioreg(text)
  local nanoseconds = text:match('"HIDIdleTime"%s*=%s*(%d+)')
  return nanoseconds and tonumber(nanoseconds) / 1e9 or nil
end

---The first number in what an idle command printed.
---@param text string
---@return number? seconds
function M.parse_seconds(text)
  local seconds = text:match("%-?%d+%.?%d*")
  return seconds and tonumber(seconds) or nil
end

---@param exec ScreensaverExec
---@param argv string[]
---@param parse fun(text: string): number?
---@return number? seconds
---@return string? error
local function ask(exec, argv, parse)
  local result, err = exec(argv, { timeout = 5, stderr = false })
  if not result then
    return nil, err or "the command didn't run"
  end
  if not result.ok then
    return nil, argv[1] .. " exited with status " .. tostring(result.code)
  end
  local seconds = parse(result.stdout or "")
  if not seconds then
    return nil, argv[1] .. " printed no idle time"
  end
  return seconds
end

---@type table<string, fun(options: table, exec: ScreensaverExec): ScreensaverIdleProvider?>
M.providers = {}

-- The `idle_command` option: any program that prints the idle time in seconds.
function M.providers.command(options, exec)
  local argv = options.idle_command
  if not argv then
    return nil
  end
  return {
    name = "command",
    platform = options.idle_platform,
    seconds = function()
      return ask(exec, argv, M.parse_seconds)
    end,
  }
end

-- The CGEventType numbers behind each kind of input. A modifier pressed alone is a key, and
-- moving with a button held is a move.
local MAC_EVENTS = {
  key = { 10, 12 },
  click = { 1, 3, 25 },
  scroll = { 22 },
  move = { 5, 6, 7, 27 },
}
-- Prints the seconds since the last event of any of the types it is given. The 1 is the HID
-- system's own record, the one HIDIdleTime is about. Reading it needs no permission.
local MAC_SINCE = [[
ObjC.import("CoreGraphics");
function run(types) {
  return Math.min(...types.map(t => $.CGEventSourceSecondsSinceLastEventType(1, Number(t)))).toFixed(3);
}]]

-- macOS: the HID system's idle time, the same clock the system screen saver uses.
function M.providers.mac(_, exec)
  local argv = { "/usr/sbin/ioreg", "-c", "IOHIDSystem", "-r", "-d", "1", "-k", "HIDIdleTime" }
  local function seconds()
    return ask(exec, argv, M.parse_ioreg)
  end
  if not seconds() then
    return nil
  end
  local function since(kinds)
    local since_argv = { "/usr/bin/osascript", "-l", "JavaScript", "-e", MAC_SINCE }
    for _, kind in ipairs(kinds) do
      for _, event in ipairs(MAC_EVENTS[kind]) do
        since_argv[#since_argv + 1] = tostring(event)
      end
    end
    return ask(exec, since_argv, M.parse_seconds)
  end
  return { name = "mac", platform = "macos", seconds = seconds, since = since }
end

-- How long what idle.ps1 said still stands. It says something every second.
local WINDOWS_FRESH = 10
-- How long to leave it before starting it again after it stopped.
local WINDOWS_RETRY = 30

---A line from idle.ps1: the seconds since any input, and since input that didn't move the pointer.
---@param text string
---@return number? idle
---@return number? other
function M.parse_windows(text)
  local idle, other = text:match("(%d+%.%d+) (%d+%.%d+)%s*$")
  return tonumber(idle), tonumber(other)
end

-- Windows: the system's own record of the last input. Only a program on the person's desktop may
-- read it, so one runs for as long as the watcher does. A Rex server that runs as a Windows
-- service isn't on a desktop. There, windows/idle-reporter.ps1 runs at sign-in and leaves the same
-- numbers in a file.
function M.providers.windows(options, exec)
  if not Platform.windows then
    return nil
  end
  local script = Token.read(Platform.directory(debug.getinfo(1, "S").source) .. "idle.ps1")
  if not script then
    return nil
  end
  local argv = Platform.powershell()
  argv[#argv + 1] = "& {\n" .. script .. "\n}"
  local report = options.state_dir .. "/idle.txt"

  local service = false
  local handle, started_at
  local idle, other, said_at
  local function start()
    started_at = os.time()
    -- Detached, or Rex would stop it when the timer that started it returns. It ends by itself
    -- once nobody reads what it prints.
    handle = exec.start(argv, {
      detach = true,
      stderr = false,
      stdout = function(chunk)
        if chunk:find("service", 1, true) then
          service = true
        end
        local new_idle, new_other = M.parse_windows(chunk)
        if new_idle then
          idle, other, said_at = new_idle, new_other, os.time()
        end
      end,
    })
  end
  start()

  ---@return number? idle
  ---@return number|string|nil other Or why there is no idle time.
  local function read()
    if service then
      local text = Token.read(report)
      local time = text and tonumber(text:match("^(%d+) "))
      if not text or not time or math.abs(os.time() - time) > WINDOWS_FRESH then
        return nil, "Rex runs as a Windows service here, so this needs windows/idle-reporter.ps1 (see the README)"
      end
      return M.parse_windows(text)
    end
    if said_at and os.time() - said_at <= WINDOWS_FRESH then
      return idle, other
    end
    if os.time() - started_at >= WINDOWS_RETRY and not (handle and handle:running()) then
      start()
    end
    return nil, "Windows hasn't said yet"
  end

  return {
    name = "windows",
    platform = "windows",
    seconds = function()
      local seconds, err = read()
      return seconds, not seconds and err or nil
    end,
    since = function(kinds)
      local wanted = {}
      for _, kind in ipairs(kinds) do
        wanted[kind] = true
      end
      -- Windows doesn't say what the input was, only whether the pointer moved with it. So it can
      -- leave out moves, and nothing finer.
      if wanted.move or not (wanted.key and wanted.click and wanted.scroll) then
        return nil, "Windows only tells a moved pointer from the rest, so only the saver's own pane can tell"
      end
      local seconds, rest = read()
      if not seconds then
        return nil, rest --[[@as string]]
      end
      return rest --[[@as number]]
    end,
  }
end

-- The order `idle = "auto"` tries providers in.
M.auto = { "command", "mac", "windows" }

---The provider to use, or nil when nothing on this machine can tell.
---@param options table Resolved options.
---@param exec ScreensaverExec `rex.exec`.
---@return ScreensaverIdleProvider? provider
---@return string? reason Why there is none.
function M.pick(options, exec)
  local choice = options.idle
  if choice == "none" then
    return nil, "idle detection is turned off"
  end
  local names = choice == "auto" and M.auto or { choice }
  for _, name in ipairs(names) do
    local make = M.providers[name]
    local provider = make and make(options, exec)
    if provider then
      return provider
    end
  end
  if choice == "auto" then
    return nil, "no idle provider works on this machine; set idle_command"
  end
  return nil, 'the "' .. tostring(choice) .. "\" idle provider doesn't work on this machine"
end

return M

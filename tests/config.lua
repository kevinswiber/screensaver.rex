-- A Rex config that loads this checkout. tests/integration.sh starts its scratch server with
-- it, and it lets you try the actions in your own session without installing anything:
--
--   rex do tests/config.lua --action screensaver_start
--   rex do tests/config.lua --action screensaver_start name=dvd
--
-- Loaded that way, by a script, it never starts or replaces a watcher.

local script_path = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

-- tests/integration.sh and tests/integration.ps1 point these at their scratch directory: a file
-- whose age is the idle time, a directory of savers, files with the only kind of input that wakes
-- one, with the saver to start, with what they cover, and with whether they wake together, if they
-- exist, and the address of a second server that stands in for another host. tests/blocks.sh sets
-- SCREENSAVER_TEST_BLOCK for savers that are Rex blocks.
local idle_file = os.getenv("SCREENSAVER_TEST_IDLE_FILE")
local savers_dir = os.getenv("SCREENSAVER_TEST_SAVERS")

---The first line of the file that an environment variable names, or nil when there is none.
---@param variable string
---@return string?
local function line_of(variable)
  local file = io.open(os.getenv(variable) or "", "r")
  local line = file and file:read("*l")
  if file then
    file:close()
  end
  return line
end

local windows = package.config:sub(1, 1) == "\\"
local idle_command = { root_dir .. "/tests/helpers/idle.sh", idle_file }
local clock = { "/bin/sh", "-c", "while :; do date; sleep 1; done" }
if windows then
  local powershell = { "powershell.exe", "-NoProfile", "-NonInteractive", "-Command" }
  idle_command = { "((Get-Date) - (Get-Item $env:SCREENSAVER_TEST_IDLE_FILE).LastWriteTime).TotalSeconds" }
  clock = { "while (1) { Get-Date -Format yyyy-MM-dd; Start-Sleep 1 }" }
  for index = #powershell, 1, -1 do
    table.insert(idle_command, 1, powershell[index])
    table.insert(clock, 1, powershell[index])
  end
end

local opts = {}
if idle_file then
  opts = {
    -- Three seconds, so that the test doesn't wait long.
    idle_minutes = 0.05,
    idle_command = idle_command,
    sessions = "all",
    dir = savers_dir,
    savers = { clock = { command = clock } },
  }
end

local host = os.getenv("SCREENSAVER_TEST_HOST")
if host and idle_file then
  opts.hosts = { host }
end

if idle_file and os.getenv("SCREENSAVER_TEST_BLOCK") and rex.plugin then
  -- tests/block/init.lua, which has the one type of block that there is.
  rex.plugin({ name = "block", module = "block" })
  opts.savers.block = { block = "test.screensaver.block", options = { word = "awake" } }
  opts.savers.refused = { block = "test.screensaver.block", options = { sound = true } }
  opts.savers.missing = { block = "test.screensaver.missing" }
end

opts.wake = line_of("SCREENSAVER_TEST_WAKE_FILE")
opts.saver = line_of("SCREENSAVER_TEST_SAVER_FILE")
opts.cover = line_of("SCREENSAVER_TEST_COVER_FILE")
opts.wake_all = line_of("SCREENSAVER_TEST_WAKE_ALL_FILE") ~= "false"

require("screensaver").setup(opts)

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
-- whose age is the idle time, a directory of savers, a file with the only kind of input that wakes
-- one, if it exists, and the address of a second server that stands in for another host.
local idle_file = os.getenv("SCREENSAVER_TEST_IDLE_FILE")
local savers_dir = os.getenv("SCREENSAVER_TEST_SAVERS")
local wake_file = io.open(os.getenv("SCREENSAVER_TEST_WAKE_FILE") or "", "r")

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

if wake_file then
  opts.wake = wake_file:read("*l")
  wake_file:close()
end

require("screensaver").setup(opts)

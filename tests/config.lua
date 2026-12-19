-- A Rex config that loads this checkout. tests/integration.sh starts its scratch server with
-- it, and it lets you try the actions in your own session without installing anything:
--
--   rex do tests/config.lua --action screensaver_start
--   rex do tests/config.lua --action screensaver_start name=dvd
--
-- Loaded that way, by a script, it never starts or replaces a watcher.

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

-- tests/integration.sh points these at its scratch directory: a file whose age is the idle
-- time, a directory of savers, and a file with the only kind of input that wakes one, if it exists.
local idle_file = os.getenv("SCREENSAVER_TEST_IDLE_FILE")
local savers_dir = os.getenv("SCREENSAVER_TEST_SAVERS")
local wake_file = io.open(os.getenv("SCREENSAVER_TEST_WAKE_FILE") or "", "r")

local opts = {}
if idle_file then
  opts = {
    -- Three seconds, so that the test doesn't wait long.
    idle_minutes = 0.05,
    idle_command = { root_dir .. "/tests/helpers/idle.sh", idle_file },
    sessions = "all",
    dir = savers_dir,
    savers = { clock = { command = { "/bin/sh", "-c", "while :; do date; sleep 1; done" } } },
  }
end

if wake_file then
  opts.wake = wake_file:read("*l")
  wake_file:close()
end

require("screensaver").setup(opts)

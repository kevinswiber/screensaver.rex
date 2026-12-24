-- Read-only exercise of the watcher’s observer with two simulated saver blocks.
-- rex do -s SESSION tests/helpers/viewers.lua --for 45s
local path = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local root = path:match("^(.*)/tests/helpers/[^/]+$") or "."
package.path = root .. "/lua/?.lua;" .. package.path
local observer = require("screensaver.viewers").new(print, function()
  return true
end)
local session = assert(rex.session_id, "select the session with -s")
observer.add(session, "first")
observer.add(session, "second")

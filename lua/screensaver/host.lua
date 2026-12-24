-- Shows savers in the sessions of another host while the person at this machine is away. The
-- watcher starts one for each host in the `hosts` option:
--
--   rex -S HOST do host.lua --all --args '{"savers": ..., "file": ..., "token": ..., "options": { ... }}'
--
-- It runs here, and its calls go to that host. The savers stay up for as long as the file holds
-- the token. Whoever sees the person come back, the watcher or any host, removes the file, and
-- that closes the savers everywhere. With `wake_all = false` they stay up until each is touched, so
-- this only opens them.

local here = debug.getinfo(1, "S").source:gsub("^@", "")
if package.config:sub(1, 1) == "\\" then
  here = here:gsub("\\", "/")
end
local lua_dir = here:match("^(.*)/screensaver/[^/]+$") or "."
package.path = lua_dir .. "/?.lua;" .. lua_dir .. "/?/init.lua;" .. package.path

local Options = require("screensaver.options")
local Pane = require("screensaver.pane")
local Registry = require("screensaver.registry")
local Token = require("screensaver.token")

local args = rex.args or {}
local options = Options.resolve(args.options)
-- The session each saver is in, by block ID.
local showing = {}

local function close_all()
  for block_id, session_id in pairs(showing) do
    Pane.close(session_id, block_id)
  end
  showing = {}
end

---Whether the person is still away. Connecting can take a while, so they may be back already.
---@return boolean
local function away()
  return Token.read(args.file) == args.token
end

rex.on("block_closed", function(_, event)
  if not (options.wake_all and event.block_id and showing[event.block_id]) then
    return
  end
  showing[event.block_id] = nil
  if event.reason == "exit" then
    -- Someone touched this saver, so the person is back for all of them.
    if away() then
      os.remove(args.file)
    end
    close_all()
  end
  if next(showing) == nil then
    rex.stop(0)
  end
end)

local function show()
  -- A watcher that was running when the plugin was updated names just one, as `saver`.
  local savers, err = Registry.find_all(options, args.savers or { args.saver })
  assert(#savers > 0, err)
  for _, session_id in ipairs(assert(Pane.sessions(options, args.platform, args.label))) do
    local panes
    panes, err = Pane.show(session_id, savers, options, true)
    for _, pane in ipairs(panes or {}) do
      if next(showing) == nil then
        -- The watcher reads this: from here on there is something to close.
        print("showing")
      end
      showing[pane.block_id] = session_id
    end
    if err and err ~= Pane.NO_WINDOW then
      io.stderr:write("can't show a saver in " .. session_id .. ": " .. err .. "\n")
    end
  end
end

-- In a timer, since Rex only lets a script at the sessions once the script has loaded.
rex.after(0, function()
  if args.close then
    -- For when the connection was lost with savers up: close the ones that were left behind.
    Pane.close_all()
    rex.stop(0)
  elseif away() then
    local ok, err = pcall(show)
    if not ok then
      io.stderr:write(tostring(err) .. "\n")
    end
  end
  if not options.wake_all then
    rex.stop(0)
  end
end)

rex.every(0.5, function()
  if options.wake_all and (next(showing) == nil or not away()) then
    close_all()
    rex.stop(0)
  end
end)

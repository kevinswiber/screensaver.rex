-- The watcher: starts savers when the person goes idle, and closes them when they are back.
--
-- The configuration file is never sent events and has no timers, so this runs beside the
-- server as a script. `setup()` starts it each time the config loads:
--
--   rex do watch.lua --all --args '{"token": ..., "token_file": ..., "options": { ... }}'
--
-- Only the newest watcher works. Each config load writes a new token to the token file, and
-- a watcher that reads a token other than its own, or finds no file, stops. That is also how
-- a watcher picks up changed options: it is replaced.

local here = debug.getinfo(1, "S").source:gsub("^@", "")
local lua_dir = here:match("^(.*)/screensaver/[^/]+$") or "."
package.path = lua_dir .. "/?.lua;" .. lua_dir .. "/?/init.lua;" .. package.path

local Idle = require("screensaver.idle")
local Options = require("screensaver.options")
local Pane = require("screensaver.pane")
local Policy = require("screensaver.policy")
local Registry = require("screensaver.registry")

local args = rex.args or {}
local options = Options.resolve(args.options)
local token, token_file = args.token, args.token_file

math.randomseed(os.time())

local last_message
---Write a line to the log, unless it only repeats the line before it.
---@param message string
local function say(message)
  if message ~= last_message then
    last_message = message
    io.stderr:write(os.date("%Y-%m-%d %H:%M:%S ") .. message .. "\n")
  end
end

---Whether this is still the watcher the config last started.
---@return boolean
local function current()
  if not token_file then
    return true
  end
  local file = io.open(token_file, "r")
  if not file then
    return false
  end
  local text = file:read("*a")
  file:close()
  return text == token
end

local provider, why = Idle.pick(options, rex.exec)
local state = Policy.new(options.idle_minutes * 60)
-- The session each showing saver is in, by block ID.
local sessions = {}

---@param session_id string
---@param block_id string
local function track(session_id, block_id)
  sessions[block_id] = session_id
  Policy.shown(state, block_id, os.time())
end

local function wake()
  for block_id, session_id in pairs(sessions) do
    if not Pane.close(session_id, block_id) then
      -- Already gone, and its block_closed isn't coming.
      sessions[block_id] = nil
      Policy.closed(state, block_id)
    end
  end
end

local function show()
  local name = Registry.choose(options, rex.exec, math.random)
  local saver, err = Registry.find(options, name or "")
  if not saver then
    say("can't start a saver: " .. tostring(err))
    return
  end
  local ids
  ids, err = Pane.sessions(options, provider and provider.platform)
  if err then
    say("can't list the sessions: " .. tostring(err))
  end
  local shown = 0
  for _, session_id in ipairs(ids) do
    local pane
    pane, err = Pane.show(session_id, saver, options)
    if pane and pane.block_id then
      track(session_id, pane.block_id)
      shown = shown + 1
    elseif not pane and err ~= Pane.NO_WINDOW then
      say("can't show " .. saver.name .. " in " .. session_id .. ": " .. tostring(err))
    end
  end
  say("idle: started " .. saver.name .. " in " .. shown .. " session(s)")
end

-- Only asked for when some input should leave the savers up.
local waking
if provider and not Options.wakes_on_all(options.wake) then
  function waking()
    if not provider.since then
      return nil
    end
    local idle, err = provider.since(options.wake)
    if not idle then
      say("can't tell what kind of input it was: " .. tostring(err))
    end
    return idle
  end
end

local timer
local look

---@param delay number
local function schedule(delay)
  if timer then
    timer:cancel()
  end
  timer = rex.after(delay, look)
end

local function act()
  local idle, err
  if provider then
    idle, err = provider.seconds()
    if not idle then
      say("can't read the idle time: " .. tostring(err))
    end
  end
  local action, delay = Policy.tick(state, idle, os.time(), waking)
  if action == "show" then
    show()
  elseif action == "wake" then
    say("active again: closing savers")
    wake()
  end
  return delay
end

function look()
  timer = nil
  if not current() then
    say("replaced by a newer watcher")
    rex.stop(0)
    return
  end
  local ok, delay = pcall(act)
  if not ok then
    say("error: " .. tostring(delay))
    delay = 5
  end
  schedule(delay)
end

rex.on("block_created", function(ctx, event)
  local session_id = event.session_id or ctx.session_id
  if event.label == Pane.LABEL and event.block_id and session_id then
    track(session_id, event.block_id)
    -- A saver is up, so look for the person coming back.
    schedule(Policy.SHOWING_DELAY)
  end
end)

rex.on("block_closed", function(_, event)
  if event.block_id and sessions[event.block_id] then
    sessions[event.block_id] = nil
    if Policy.closed(state, event.block_id, event.reason) then
      -- Someone touched one saver, so the person is back for all of them.
      wake()
    end
  end
end)

say(
  "watching: idle "
    .. (provider and provider.name or "unknown (" .. tostring(why) .. ")")
    .. ", start after "
    .. tostring(options.idle_minutes)
    .. " min"
)

-- Savers already showing, from before this watcher started.
for _, pane in ipairs(Pane.showing()) do
  track(pane.session_id, pane.block_id)
end

schedule(1)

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
if package.config:sub(1, 1) == "\\" then
  here = here:gsub("\\", "/")
end
local lua_dir = here:match("^(.*)/screensaver/[^/]+$") or "."
package.path = lua_dir .. "/?.lua;" .. lua_dir .. "/?/init.lua;" .. package.path

local ByHand = require("screensaver.byhand")
local Idle = require("screensaver.idle")
local Options = require("screensaver.options")
local Pane = require("screensaver.pane")
local Policy = require("screensaver.policy")
local Registry = require("screensaver.registry")
local Token = require("screensaver.token")

local args = rex.args or {}
local options = Options.resolve(args.options)
local token, token_file = args.token, args.token_file
if args.args_file then
  os.remove(args.args_file)
end

math.randomseed(os.time())

local last_message
---Write a line to the log, unless it only repeats the line before it.
---@param message string
local function say(message)
  if message ~= last_message then
    last_message = message
    local line = os.date("%Y-%m-%d %H:%M:%S ") .. message .. "\n"
    -- On Windows two watchers can't both have the log as their standard error.
    local log = args.log and io.open(args.log, "a")
    if log then
      log:write(line)
      log:close()
    else
      io.stderr:write(line)
    end
  end
end

---Whether this is still the watcher the config last started.
---@return boolean
local function current()
  return not token_file or Token.read(token_file) == token
end

local provider, why = Idle.pick(options, rex.exec)
local state = Policy.new(options.idle_minutes * 60)
-- The session each showing saver is in, by block ID.
local sessions = {}
local viewers
local pause_unseen = options.pause_unseen and not options.observe_viewers
if (options.observe_viewers or options.pause_unseen) and options.sessions == "attached" then
  local signal = pause_unseen and require("screensaver.pause").new(say) or nil
  viewers = require("screensaver.viewers").new(say, current, signal)
end

local function forget(block_id)
  if viewers then
    viewers.remove(sessions[block_id], block_id)
  end
  sessions[block_id] = nil
end

---@param session_id string
---@param block_id string
local function track(session_id, block_id)
  sessions[block_id] = session_id
  Policy.shown(state, block_id, os.time())
end

-- Other hosts' savers stay up while this file holds the token they were started with. See host.lua.
local hosts_file = options.state_dir .. "/hosts.token"
-- What the policy knows those savers as, since none of their blocks are on this server.
local HOSTS = "hosts"
local host_script = lua_dir .. "/screensaver/host.lua"
-- The script that shows savers on each other host, by the host's label, and whether it has shown any.
local host_scripts = {} ---@type table<string, { handle: table, shown: boolean }>

---@param label string
---@param host_args table
---@return { handle: table, shown: boolean }? script
local function start_host(label, host_args)
  local json, err = rex.json.encode(host_args)
  local script = { shown = false }
  if json then
    local cli = os.getenv("SCREENSAVER_REX") or options.rex_cli or "rex"
    script.handle, err = rex.exec.start(
      { cli, "--autostart=false", "-S", label, "do", host_script, "--all", "--args", json },
      {
        -- Detached, or Rex would stop it when the timer that started it returns.
        detach = true,
        stdout = function(chunk)
          script.shown = script.shown or chunk:find("showing", 1, true) ~= nil
        end,
        stderr = function(chunk)
          -- `rex do` also says there what it is listening for.
          local message = chunk:gsub("%s+$", "")
          if not message:find("^listening:") and not message:find("^running:") then
            say(label .. ": " .. message)
          end
        end,
      }
    )
  end
  if not script.handle then
    say("can't reach " .. label .. ": " .. tostring(err))
    return nil
  end
  return script
end

-- Whether a script was cut off from its host with savers up there.
---@param script { handle: table, shown: boolean }
---@return boolean
local function cut_off(script)
  if script.handle:running() then
    return false
  end
  local result = script.handle:wait(0)
  return script.shown and not (result and result.ok)
end

local function show_on_hosts()
  if #options.hosts == 0 then
    return
  end
  local platform = provider and provider.platform
  local label = options.sessions ~= "all" and Pane.app_label(platform) or nil
  if options.sessions ~= "all" and not label then
    say("no Rex app on this machine has a label, so its sessions on other hosts can't be told apart")
    return
  end
  local hosts_token = Token.new()
  local ok, err = Token.write(hosts_file, hosts_token)
  if not ok then
    say("can't start savers on other hosts: " .. tostring(err))
    return
  end
  Policy.shown(state, HOSTS, os.time())
  local name = Registry.choose_portable(options, rex.exec, math.random)
  for _, host in ipairs(options.hosts) do
    host_scripts[host] = start_host(host, {
      saver = name,
      options = options,
      platform = platform,
      label = label,
      file = hosts_file,
      token = hosts_token,
    })
  end
end

local function wake_hosts()
  if not state.showing[HOSTS] then
    return
  end
  os.remove(hosts_file)
  Policy.closed(state, HOSTS)
  for host, script in pairs(host_scripts) do
    if cut_off(script) then
      start_host(host, { close = true })
    end
  end
  host_scripts = {}
end

-- Whether any host shows a saver, may still, or is about to.
---@return boolean
local function hosts_showing()
  for _, script in pairs(host_scripts) do
    if script.handle:running() or cut_off(script) then
      return true
    end
  end
  return false
end

local function wake()
  wake_hosts()
  for block_id, session_id in pairs(sessions) do
    if viewers then
      viewers.remove(session_id, block_id)
    end
    if not Pane.close(session_id, block_id) then
      -- Already gone, and its block_closed isn't coming.
      forget(block_id)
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
  -- A window where someone runs a saver in a pane of their own has one already.
  local looked, by_hand = pcall(ByHand.sessions, ids, options, rex.exec)
  if not looked then
    say("can't look for savers started by hand: " .. tostring(by_hand))
    by_hand = {}
  end
  local shown, left = 0, 0
  for _, session_id in ipairs(ids) do
    if by_hand[session_id] then
      left = left + 1
    else
      local pane
      local path
      if viewers and pause_unseen and saver.command and saver.pause_file then
        path = options.state_dir .. "/pause-" .. Token.new()
      end
      pane, err = Pane.show(session_id, saver, options, false, path)
      if pane and pane.block_id then
        track(session_id, pane.block_id)
        if viewers and not pane.already and (path or options.observe_viewers) then
          viewers.add(session_id, pane.block_id, path)
        end
        shown = shown + 1
      elseif not pane and err ~= Pane.NO_WINDOW then
        say("can't show " .. saver.name .. " in " .. session_id .. ": " .. tostring(err))
      end
    end
  end
  local message = "idle: started " .. saver.name .. " in " .. shown .. " session(s)"
  if left > 0 then
    message = message .. ", and left " .. left .. " where a saver runs already"
  end
  say(message)
  show_on_hosts()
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
  if state.showing[HOSTS] then
    if not Token.read(hosts_file) then
      say("active again on another host: closing savers")
      wake()
    elseif not hosts_showing() then
      -- No session there was open in the app, or no host answered.
      wake_hosts()
    end
  end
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
    if viewers then
      for block, session in pairs(sessions) do
        viewers.remove(session, block)
      end
    end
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
    forget(event.block_id)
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

-- The ones on other hosts belong to the watcher before this one. Without the file they close.
os.remove(hosts_file)

-- In a timer, since Rex only lets a script at the sessions once the script has loaded.
rex.after(0, function()
  -- Savers already showing, from before this watcher started.
  for _, pane in ipairs(Pane.showing()) do
    track(pane.session_id, pane.block_id)
  end
  schedule(1)
end)

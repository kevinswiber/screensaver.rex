-- screensaver.rex: a screensaver for Rex. When you stop typing and moving the pointer, a
-- floating pane opens over each session you have open, or over each of its panes, and a saver
-- plays in it until you are back. See README.md.
--
--   require("screensaver").setup({ idle_minutes = 5, saver = "dvd" })

local Options = require("screensaver.options")
local Pane = require("screensaver.pane")
local Platform = require("screensaver.platform")
local Registry = require("screensaver.registry")
local Token = require("screensaver.token")

local M = {}

M.options = Options.resolve()
-- What became of starting the watcher, for the status action.
M.watcher = { started = false }

local lua_dir = Platform.directory(debug.getinfo(1, "S").source)
local watch_script = lua_dir .. "watch.lua"

-- Starts the watcher. The config may not wait on a command, so everything slow happens in
-- this shell, after `setup()` has returned: making the state directory, finding the rex CLI,
-- and writing the token that retires the watcher before this one.
--
-- The server that loaded the config is this shell's parent, and the CLI is the same program,
-- so the watcher runs the server's own version of rex. launch.ps1 does the same on Windows.
local LAUNCH = [[
state=$1 token=$2 script=$3 args=$4 cli=$5
umask 077
mkdir -p "$state" || exit 1
if [ -z "$cli" ]; then
  cli=$(readlink "/proc/$PPID/exe" 2>/dev/null) || cli=$(ps -o comm= -p "$PPID" 2>/dev/null)
  case "$cli" in
    */rex) [ -x "$cli" ] || cli= ;;
    *) cli= ;;
  esac
fi
[ -n "$cli" ] || cli=$(command -v rex 2>/dev/null)
for candidate in \
  "$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex" \
  "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"; do
  [ -n "$cli" ] || { [ -x "$candidate" ] && cli=$candidate; }
done
log=$state/watcher.log
# Appended to, so that a watcher on its way out can still write its last line. Kept small.
[ "$(wc -c < "$log" 2>/dev/null || echo 0)" -lt 262144 ] || : > "$log"
if [ -z "$cli" ]; then
  echo "screensaver: can't find the rex CLI; set the rex_cli option" >> "$log"
  exit 1
fi
printf %s "$token" > "$state/watcher.token" || exit 1
export SCREENSAVER_REX="$cli"
exec "$cli" --autostart=false do "$script" --all --args "$args" >> "$log" 2>&1
]]

---@param message string
local function fail(message)
  error(message, 0)
end

---@param state string The state directory.
---@param token string
---@return table? handle
---@return string? error
local function launch_on_windows(state, token)
  local args_file = state .. "/watcher-" .. token .. ".json"
  local script = Token.read(lua_dir .. "launch.ps1")
  local args, err = rex.json.encode({
    token = token,
    token_file = state .. "/watcher.token",
    options = M.options,
    args_file = args_file,
    log = state .. "/watcher.log",
  })
  if not script or not args then
    return nil, err or "launch.ps1 is missing"
  end
  local argv = Platform.powershell()
  argv[#argv + 1] = script
  return rex.exec.start(argv, {
    detach = true,
    stdout = false,
    stderr = false,
    env = {
      SCREENSAVER_STATE = state,
      SCREENSAVER_TOKEN = token,
      SCREENSAVER_WATCH = watch_script,
      SCREENSAVER_ARGS = args,
      SCREENSAVER_ARGS_FILE = args_file,
      SCREENSAVER_REX = M.options.rex_cli or false,
    },
  })
end

local function start_watcher()
  local state = M.options.state_dir
  local token = Token.new()
  if Platform.windows then
    local handle, err = launch_on_windows(state, token)
    M.watcher = { started = handle ~= nil, error = err, log = state .. "/watcher.log" }
    return
  end
  local args, err = rex.json.encode({ token = token, token_file = state .. "/watcher.token", options = M.options })
  local handle
  if args then
    handle, err = rex.exec.start(
      { "/bin/sh", "-c", LAUNCH, "screensaver", state, token, watch_script, args, M.options.rex_cli or "" },
      { detach = true, stdout = false, stderr = false }
    )
  end
  M.watcher = { started = handle ~= nil, error = err, log = state .. "/watcher.log" }
end

---Start a saver over the session's active window, or one over each of its panes.
---@param ctx RexContext
---@param name? string The saver, or the one the `saver` option picks.
---@return { saver?: string, block_id: string, already?: boolean, panes?: table[], warning?: string } started
---  The saver with the focus, and with `cover = "panes"` all of them, and what went wrong with the
---  others. One that was up before has no name there, since nothing says which it is. Over a window,
---  `saver` is then the one that would have started.
local function start(ctx, name)
  -- Set when the session is on another host. This runs here all the same, and the app passes the
  -- calls on.
  local remote = ctx.server ~= nil
  if not ctx.session_id then
    fail("The screensaver needs a session to show in")
  end
  local names = { name }
  if not name then
    local pick = remote and Registry.choose_portable or Registry.choose
    names = pick(M.options, rex.exec, math.random)
  end
  local savers, err = Registry.find_all(M.options, names)
  if #savers == 0 then
    fail(tostring(err))
  end
  local panes
  panes, err = Pane.show(ctx.session_id, savers, M.options, remote)
  if not panes then
    fail("Could not start the screensaver: " .. tostring(err))
  end
  ---@cast panes -nil
  local main = panes[1]
  local all = {}
  for index, pane in ipairs(panes) do
    main = pane.focus and pane or main
    all[index] = { saver = pane.saver, block_id = pane.block_id, already = pane.already }
  end
  if err and not main.focus then
    -- One that was left out doesn't matter while another is up to take the key that wakes it.
    fail("The screensaver is up, but " .. err)
  end
  return {
    saver = main.saver or M.options.cover == "window" and savers[1].name or nil,
    block_id = main.block_id,
    already = main.already,
    panes = M.options.cover == "panes" and all or nil,
    warning = err,
  }
end

---Every saver, with where it comes from.
---@return ScreensaverSaver[]
function M.list()
  local savers = {}
  for _, name in ipairs(Registry.names(M.options, rex.exec)) do
    local saver = Registry.find(M.options, name)
    if saver then
      savers[#savers + 1] = saver
    end
  end
  return savers
end

---Whether a person ran the action from the app. Nothing shows them what an action returns, so
---they get a list in the palette instead. A script gets the result.
---@param ctx RexContext
---@return boolean
local function by_hand(ctx)
  return ctx.origin == "palette" or ctx.origin == "key"
end

---Show a list in the command palette.
---@param title string
---@param placeholder string
---@param items table[]
---@return string? id The item chosen, or nil when the list was dismissed.
local function show_list(title, placeholder, items)
  local choice, reason, detail = rex.ui.pick({ title = title, placeholder = placeholder, items = items })
  if type(choice) == "string" then
    return choice
  end
  if reason == "cancelled" or reason == "timeout" then
    return nil
  end
  if reason == "no_client" then
    fail("No Rex app is connected to show the list")
  end
  fail("Could not show the list: " .. tostring(detail or reason or "no answer"))
end

---@param ctx RexContext
local function choose(ctx)
  local items = {}
  for _, saver in ipairs(M.list()) do
    local detail = saver.command and table.concat(saver.command, " ") or saver.path or saver.block
    items[#items + 1] = { id = saver.name, title = saver.title, subtitle = detail, detail = saver.source }
  end
  local choice = show_list("Screensaver", "Choose a saver to start", items)
  return choice and start(ctx, choice) or nil
end

---The status, as the rows of a list.
---@param showing table[] The savers showing now.
---@return table[]
local function status_rows(showing)
  local options = M.options
  local starts = "Only from the actions"
  if options.watch and options.idle_minutes > 0 then
    starts = string.format("After %g minute%s idle", options.idle_minutes, options.idle_minutes == 1 and "" or "s")
  end
  local saver = options.saver
  if type(saver) == "table" then
    saver = "At random from " .. table.concat(saver, ", ")
  elseif saver == "random" then
    saver = "At random from every saver"
  end
  local watcher = "Off"
  if M.watcher.started then
    watcher = "Started, with its log in " .. M.watcher.log
  elseif options.watch then
    watcher = "Not started: " .. tostring(M.watcher.error or "a script loaded this config")
  end
  return {
    { id = "starts", title = "Starts", subtitle = starts },
    { id = "saver", title = "Saver", subtitle = saver },
    { id = "cover", title = "Covers", subtitle = options.cover == "panes" and "Each pane" or "The window" },
    {
      id = "hosts",
      title = "Other hosts",
      subtitle = #options.hosts > 0 and table.concat(options.hosts, ", ") or "Only from the actions",
    },
    {
      id = "wakes",
      title = "Wakes on",
      subtitle = table.concat(options.wake, ", ") .. (options.wake_all and "" or ", each saver on its own"),
    },
    { id = "watcher", title = "Watcher", subtitle = watcher },
    { id = "showing", title = "Showing now", subtitle = #showing == 0 and "None" or tostring(#showing) },
  }
end

---@param opts? table
function M.setup(opts)
  M.options = Options.resolve(opts)

  rex.action({
    name = "screensaver_start",
    title = "Start Screensaver",
    description = "Open a saver in a floating pane over this window, or over each of its panes",
    category = "Screensaver",
    keywords = "screen saver idle lock dvd float",
    args = { name = "string?" },
    run = function(ctx, args)
      return start(ctx, args.name)
    end,
  })
  rex.action({
    name = "screensaver_choose",
    title = "Choose Screensaver…",
    description = "Pick a saver from the list and start it",
    category = "Screensaver",
    keywords = "screen saver preview pick list",
    run = choose,
  })
  rex.action({
    name = "screensaver_stop",
    title = "Stop Screensaver",
    description = "Close every saver that is showing, in every session",
    category = "Screensaver",
    keywords = "screen saver close wake",
    run = function()
      return { closed = Pane.close_all() }
    end,
  })
  rex.action({
    name = "screensaver_list",
    title = "List Screensavers",
    description = "List every saver and where it comes from",
    category = "Screensaver",
    run = function(ctx)
      if by_hand(ctx) then
        return choose(ctx)
      end
      return { savers = M.list() }
    end,
  })
  rex.action({
    name = "screensaver_status",
    title = "Screensaver Status",
    description = "Show the options in use, whether the watcher started, and the savers showing",
    category = "Screensaver",
    run = function(ctx)
      local showing = Pane.showing()
      if by_hand(ctx) then
        show_list("Screensaver Status", "Filter", status_rows(showing))
        return nil
      end
      return { options = M.options, watcher = M.watcher, showing = showing }
    end,
  })

  if M.options.key then
    rex.bind(M.options.key, "screensaver_start")
  end

  M.watcher = { started = false }
  -- Only a server loading its config runs the watcher. A script that loads the config, as
  -- `rex do init.lua --action NAME` does, has rex.args, and leaves the running watcher alone.
  -- rex.sleep can't tell the two apart: a config load has it too since Rex 1.1.
  if rex.args == nil then
    if M.options.watch then
      start_watcher()
    else
      -- Retire a watcher that an earlier load started.
      os.remove(M.options.state_dir .. "/watcher.token")
    end
  end
end

return M

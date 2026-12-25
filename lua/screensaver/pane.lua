-- The floating panes that savers run in: opening them over a session's active window, finding the
-- ones that are open, and closing them. Every function here calls the server, so none may run
-- while the config loads.
local Bundle = require("screensaver.bundle")
local Layout = require("screensaver.layout")
local Platform = require("screensaver.platform")

local M = {}

-- The type of block that a saver runs in, unless it is a type of block itself.
M.FLAVOR = "com.superlogical.terminal.shell"
-- The error `show` gives for a session with nothing to cover.
M.NO_WINDOW = "The session has no window"

M.run_script = Platform.directory(debug.getinfo(1, "S").source) .. "run.lua"

-- A Lua saver runs under `rex do`. Rex gives every terminal its own directory in REX_BIN_DIR,
-- so the pane finds the same rex that serves it.
local RUN = 'exec "${REX_BIN_DIR:+$REX_BIN_DIR/}rex" --autostart=false do "$0" --args "$1"'

-- A program doesn't know about the savers beside it, so run.lua sees to them once it has ended.
-- Ctrl-C ends the program, and not this shell with it.
local RUN_PROGRAM = "trap : INT; run=$1 args=$2; shift 2; "
  .. '"$@"; exec "${REX_BIN_DIR:+$REX_BIN_DIR/}rex" --autostart=false do "$run" --args "$args"'

---@param value table
---@return string
local function encode(value)
  local json, err = rex.json.encode(value)
  if not json then
    error(err, 0)
  end
  return json
end

---Whether the server can make a type of block. If it can't be asked, opening one tells instead.
---@param name string
---@return boolean
local function has_block_type(name)
  local result = rex.call("block_creator.list")
  for _, creator in ipairs(result and result.creators or {}) do
    for _, flavor in ipairs(creator.flavors or {}) do
      if flavor.flavor == name then
        return true
      end
    end
  end
  return result == nil
end

---Get a saver ready to run, or raise an error when it can't. What it needs is read once, here, so
---that nothing can go wrong between one pane and the next.
---@param saver ScreensaverSaver
---@param options ScreensaverOptions
---@param remote? boolean Whether the session is on another host, where this plugin's files aren't.
---@return fun(place: ScreensaverPlace): table run Gives the options of the block that runs it in a
---  place. It is told where it is so that it can leave things as they were.
local function prepare(saver, options, remote)
  if saver.block then
    local named = 'the "' .. saver.name .. '" saver is a ' .. saver.block .. " block, "
    if remote then
      error(named .. "which can't open on another host", 0)
    end
    if not has_block_type(saver.block) then
      error(named .. "and this server has no such block type", 0)
    end
    return function()
      return saver.options or {}
    end
  end
  if saver.command then
    -- Through the login shell, so that the program is found on the person's PATH.
    if options.cover ~= "panes" or remote or Platform.windows then
      return function()
        return { command = saver.command }
      end
    end
    return function(place)
      local command =
        { "/bin/sh", "-c", RUN_PROGRAM, "screensaver", M.run_script, encode({ leave = true, place = place }) }
      for _, word in ipairs(saver.command) do
        command[#command + 1] = word
      end
      return { command = command }
    end
  end
  ---@param place ScreensaverPlace
  ---@return string
  local function args(place)
    return encode({ saver = saver.path, name = saver.name, wake = options.wake, place = place })
  end
  if remote then
    local env, err = Bundle.env(saver.path)
    if not env then
      error(err, 0)
    end
    return function(place)
      -- No shell, since there is no telling which the host has. Rex finds itself in any terminal.
      local command = { "rex", "--autostart=false", "do", "-e", Bundle.BOOT, "--args", args(place) }
      return { shell = "none", login = false, command = command, env = env }
    end
  end
  return function(place)
    local command = { "/bin/sh", "-c", RUN, M.run_script, args(place) }
    if Platform.windows then
      command = { "rex.exe", "--autostart=false", "do", M.run_script, "--args", args(place) }
    end
    return { shell = "none", login = false, command = command }
  end
end

---@param view table
---@param window_id string
---@return table window
local function window_in(view, window_id)
  for _, window in ipairs(view.windows or {}) do
    if window.window_id == window_id then
      return window
    end
  end
  return {}
end

---@class ScreensaverPane
---@field block_id string
---@field layer_id? string
---@field saver? string The saver in it, when this call opened it.
---@field covers? string The pane it was opened over, when it covers just one.
---@field focus boolean Whether it has the focus.
---@field already? boolean Whether it was showing before.
---@field pause_file? string The file that asks the program in it to pause.
---@field place? ScreensaverPlace How to leave things, when the saver can't see to that on its way out.

---Open savers over a session's active window: one over all of it, or one over each of its panes,
---as the `cover` option says. A window that already shows any keeps them, and gets no more, except
---over its bare panes when savers wake apart.
---@param session_id string
---@param savers ScreensaverSaver[] Given out in order, and over again when there are more panes.
---@param options ScreensaverOptions
---@param remote? boolean Whether the session is on another host.
---@param covers? table<string, string> The pane each saver is known to cover. See `Layout.spots`.
---@param pause_path? fun(): string Names a new file that asks a program to pause, for an idle launch on
---  this server. Each program that can pause gets its own. See pause.lua.
---@return ScreensaverPane[]? panes Every saver in the window, the ones from before first. At least one.
---@return string? error Why there are none, or what went wrong with one that was left out.
function M.show(session_id, savers, options, remote, covers, pause_path)
  local view, err = rex.call("session.view", { session_id = session_id })
  if not view then
    return nil, err
  end
  local window_id = view.active_window_id
  if not window_id then
    return nil, M.NO_WINDOW
  end
  local window = window_in(view, window_id)
  local panes = {} ---@type ScreensaverPane[]
  for _, shown in ipairs(Layout.find(view)) do
    if shown.window_id == window_id then
      panes[#panes + 1] = {
        block_id = shown.block_id,
        layer_id = shown.layer_id,
        focus = shown.block_id == window.focused_block_id,
        already = true,
      }
    end
  end
  local spots, zoomed = Layout.spots(window, options, covers)
  if #spots == 0 then
    return panes
  end

  -- All of them are ready before any opens, so that a saver that can't run leaves no pane without one.
  local failed ---@type string?
  local ready = {} ---@type { name: string, flavor: string, pauses: boolean?, run: fun(place: ScreensaverPlace): table }[]
  for _, saver in ipairs(savers) do
    if #ready < #spots then
      local ok, run = pcall(prepare, saver, options, remote)
      if ok then
        ready[#ready + 1] = {
          name = saver.name,
          flavor = saver.block or M.FLAVOR,
          pauses = saver.command and saver.pause_file,
          run = run,
        }
      else
        failed = tostring(run)
      end
    end
  end
  if #ready == 0 then
    spots = {}
  end
  local apart = not options.wake_all
  local layouts, pause_files, places = {}, {}, {}
  for index, spot in ipairs(spots) do
    local saver = ready[(index - 1) % #ready + 1]
    local place = {
      session = session_id,
      window = window_id,
      focused = apart and spot.block_id or window.focused_block_id,
      apart = apart or nil,
    }
    local block_options = saver.run(place)
    if saver.flavor ~= M.FLAVOR then
      places[index] = place
    end
    if pause_path and saver.pauses and not remote then
      pause_files[index] = pause_path()
      block_options.env = { SCREENSAVER_PAUSE_FILE = pause_files[index] }
    end
    layouts[index] = rex.layout.block({
      flavor = saver.flavor,
      label = Layout.LABEL,
      -- An empty table could reach a block's plugin as a list, which it can refuse.
      options = next(block_options) ~= nil and block_options or nil,
    })
  end

  local ended ---@type RexSessionZoomBlockResult?
  if zoomed and #spots > 0 then
    -- It ends anyway once a saver has the focus. Until then the watcher would see savers over panes
    -- that the zoom hides, and close them.
    ended, err = rex.call("session.zoom_block", { session_id = session_id, block_id = zoomed, zoom = false })
    if not ended then
      return #panes > 0 and panes or nil, "can't end the zoom: " .. tostring(err)
    end
  end
  local opened = {} ---@type { layer_id: string, spot: ScreensaverSpot }[]
  for index, spot in ipairs(spots) do
    local saver = ready[(index - 1) % #ready + 1]
    local result
    result, err = rex.call("session.new_layer", {
      session_id = session_id,
      window_id = window_id,
      bounds = spot.bounds,
      -- One is focused, so that the key that wakes the savers goes to it and not to the pane below.
      focus = spot.focus,
      layout = layouts[index],
    })
    local block_id = result and result.block_ids and result.block_ids[1]
    if result and block_id then
      -- Whoever makes a pane owns it, and a terminal's size is up to its owner. Give it up, so that
      -- the app showing it sizes it to the window at once. Kept, it would stay at 80x24 until the
      -- pointer moved over the window, and the saver would start over then.
      rex.call("session.disown_block", { session_id = session_id, block_ids = { block_id } })
      opened[#opened + 1] = { layer_id = result.layer_id, spot = spot }
      panes[#panes + 1] = {
        block_id = block_id,
        layer_id = result.layer_id,
        saver = saver.name,
        covers = spot.block_id,
        focus = spot.focus,
        pause_file = pause_files[index],
        place = places[index],
      }
    else
      failed = err or "Rex opened no pane"
      if saver.flavor ~= M.FLAVOR then
        -- Its plugin can refuse the options, and says so in words that don't name the saver.
        failed = 'the "' .. saver.name .. '" saver: ' .. failed
      end
    end
  end
  if #panes == 0 then
    view = ended and rex.call("session.view", { session_id = session_id })
    if ended and view and view.revision == ended.revision then
      -- Nothing has happened since the zoom ended, so leave things as they were.
      rex.call("session.zoom_block", { session_id = session_id, block_id = zoomed, zoom = true })
    end
    return nil, failed
  end
  -- They open in front of everything. Each belongs right in front of its pane, or a floating pane would
  -- still be behind the savers over the tiles once its own is gone. The last goes first, since the next
  -- goes behind it.
  for index = #opened, 1, -1 do
    local spot = opened[index].spot
    if spot.block_id then
      local ordered
      ordered, err = rex.call(spot.layer_id and "session.raise_layer" or "session.lower_layer", {
        session_id = session_id,
        layer_id = opened[index].layer_id,
        relative_layer_id = spot.layer_id,
      })
      if not ordered then
        failed = "can't put it behind what is in front of its pane: " .. tostring(err)
      end
    end
  end
  for _, pane in ipairs(panes) do
    if pane.focus then
      return panes, failed
    end
  end
  -- The one that was to have the focus didn't open, so another takes it.
  local main = panes[#panes]
  local focused
  focused, err = rex.call("session.focus_block", { session_id = session_id, block_id = main.block_id })
  main.focus = focused ~= nil
  if not focused then
    failed = "no saver has the focus: " .. tostring(err)
  end
  return panes, failed
end

---Keep each saver in a session over its pane, for savers that wake apart, whichever of the two was
---resized. One whose pane has closed, or is out of sight behind a zoomed one, closes.
---@param session_id string
---@param options ScreensaverOptions
---@param covers table<string, string> See `Layout.moved`.
---@param holds table<string, ScreensaverHold> See `Layout.moved`.
---@param settled? boolean See `Layout.moved`.
---@return boolean? dragging Whether someone dragged a saver, so that this has to be done again, settled,
---  once they are done. Nil when the session can't be looked at.
function M.follow(session_id, options, covers, holds, settled)
  local view = rex.call("session.view", { session_id = session_id })
  if not view then
    return nil
  end
  local dragging = false
  for _, window in ipairs(view.windows or {}) do
    local moved, resized, dragged = Layout.moved(window, options, covers, holds, settled)
    dragging = dragging or dragged
    for _, change in ipairs(resized) do
      change.session_id = session_id
      rex.call(change.layer_id and "session.resize_layer" or "session.resize_pane", change)
    end
    for _, saver in ipairs(moved) do
      if not saver.bounds then
        M.close(session_id, saver.block_id)
      elseif
        rex.call("session.resize_layer", {
          session_id = session_id,
          layer_id = saver.layer_id,
          bounds = saver.bounds,
        })
      then
        -- Known only now. Had it failed, the saver would seem to have been dragged from there.
        holds[saver.block_id].seen = saver.bounds
      end
    end
  end
  return dragging
end

---Close one saver pane. Its floating layer goes with it.
---@param session_id string
---@param block_id string
---@return boolean ok
---@return string? error
function M.close(session_id, block_id)
  local result, err = rex.call("block.close", { session_id = session_id, block_id = block_id })
  return result ~= nil, err
end

---@return string[] session_ids
---@return string? error
local function all_sessions()
  local result, err = rex.call("session.list")
  if not result then
    return {}, err
  end
  local ids = {}
  for _, session in ipairs(result.sessions or {}) do
    ids[#ids + 1] = session.session_id
  end
  return ids
end

---Every saver pane on the server, by session.
---@return { session_id: string, block_id: string }[]
function M.showing()
  local found = {}
  for _, session_id in ipairs(all_sessions()) do
    local view = rex.call("session.view", { session_id = session_id })
    for _, pane in ipairs(view and Layout.find(view) or {}) do
      found[#found + 1] = { session_id = session_id, block_id = pane.block_id }
    end
  end
  return found
end

---Close every saver pane on the server.
---@return integer closed
function M.close_all()
  local closed = 0
  for _, pane in ipairs(M.showing()) do
    if M.close(pane.session_id, pane.block_id) then
      closed = closed + 1
    end
  end
  return closed
end

---The sessions that get a saver when the person goes idle.
---@param options ScreensaverOptions
---@param platform? string Only count Rex apps on this platform, the one idle time was measured on.
---@param label? string Only count the app with this label. Another host may have other people's.
---@return string[] session_ids
---@return string? error
function M.sessions(options, platform, label)
  if options.sessions == "all" then
    return all_sessions()
  end
  local result, err = rex.call("client.list", { kinds = { "app" } })
  if not result then
    return {}, err
  end
  local ids, seen = {}, {}
  for _, client in ipairs(result.clients or {}) do
    local there = client.connection_state ~= "lost"
    local info = client.info or {}
    local matches = (not platform or info.platform == platform) and (not label or info.label == label)
    if there and matches then
      for _, session_id in ipairs(client.session_ids or {}) do
        if not seen[session_id] then
          seen[session_id] = true
          ids[#ids + 1] = session_id
        end
      end
    end
  end
  return ids
end

---The label of this machine's Rex app, which it goes by on every host it connects to.
---@param platform? string
---@return string? label
function M.app_label(platform)
  local result = rex.call("client.list", { kinds = { "app" } })
  for _, client in ipairs(result and result.clients or {}) do
    local info = client.info or {}
    if info.label and client.connection_state ~= "lost" and (not platform or info.platform == platform) then
      return info.label
    end
  end
  return nil
end

return M

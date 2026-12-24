-- The floating pane a saver runs in: opening it over a session's active window, finding the
-- ones that are open, and closing them. Every function here calls the server, so none may run
-- while the config loads.
local Bundle = require("screensaver.bundle")
local Platform = require("screensaver.platform")

local M = {}

-- A saver's pane is known by its label, so that the watcher, the actions, and a restarted
-- watcher all agree on which panes are savers without keeping a list anywhere.
M.LABEL = "Screensaver"
M.FLAVOR = "com.superlogical.terminal.shell"
-- The error `show` gives for a session with nothing to cover.
M.NO_WINDOW = "The session has no window"

M.run_script = Platform.directory(debug.getinfo(1, "S").source) .. "run.lua"

-- A Lua saver runs under `rex do`. Rex gives every terminal its own directory in REX_BIN_DIR,
-- so the pane finds the same rex that serves it.
local RUN = 'exec "${REX_BIN_DIR:+$REX_BIN_DIR/}rex" --autostart=false do "$0" --args "$1"'

---The terminal options that run a saver.
---@param saver ScreensaverSaver
---@param options ScreensaverOptions
---@param remote? boolean Whether the session is on another host, where this plugin's files aren't.
---@return table
function M.block_options(saver, options, remote)
  if saver.command then
    -- Through the login shell, so that the program is found on the person's PATH.
    return { command = saver.command }
  end
  local args, err = rex.json.encode({ saver = saver.path, name = saver.name, wake = options.wake })
  if not args then
    error(err, 0)
  end
  if remote then
    local env
    env, err = Bundle.env(saver.path)
    if not env then
      error(err, 0)
    end
    -- No shell, since there is no telling which the host has. Rex finds itself in any terminal.
    local command = { "rex", "--autostart=false", "do", "-e", Bundle.BOOT, "--args", args }
    return { shell = "none", login = false, command = command, env = env }
  end
  if Platform.windows then
    return {
      shell = "none",
      login = false,
      command = { "rex.exe", "--autostart=false", "do", M.run_script, "--args", args },
    }
  end
  return { shell = "none", login = false, command = { "/bin/sh", "-c", RUN, M.run_script, args } }
end

---The saver panes in a session's view.
---@param view table As `session.view` returns it.
---@return { block_id: string, layer_id?: string, window_id: string }[]
function M.find(view)
  local found = {}
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      if layer.kind ~= "tiled" then
        for _, block in ipairs(layer.blocks or {}) do
          if block.label == M.LABEL then
            found[#found + 1] = { block_id = block.block_id, layer_id = layer.layer_id, window_id = window.window_id }
          end
        end
      end
    end
  end
  return found
end

---Open a saver over a session's active window. A window that already shows one keeps it.
---@param session_id string
---@param saver ScreensaverSaver
---@param options ScreensaverOptions
---@param remote? boolean Whether the session is on another host.
---@return { block_id: string, layer_id?: string, already?: boolean }? pane
---@return string? error
---@param pause_file? string Only for a local idle launch.
function M.show(session_id, saver, options, remote, pause_file)
  local view, err = rex.call("session.view", { session_id = session_id })
  if not view then
    return nil, err
  end
  local window_id = view.active_window_id
  if not window_id then
    return nil, M.NO_WINDOW
  end
  for _, shown in ipairs(M.find(view)) do
    if shown.window_id == window_id then
      return { block_id = shown.block_id, layer_id = shown.layer_id, already = true }
    end
  end
  local ok, block_options = pcall(M.block_options, saver, options, remote)
  if not ok then
    return nil, tostring(block_options)
  end
  local result
  if pause_file and saver.command and not remote then
    block_options.env = { SCREENSAVER_PAUSE_FILE = pause_file }
  end
  result, err = rex.call("session.new_layer", {
    session_id = session_id,
    window_id = window_id,
    bounds = options.bounds,
    -- Focused, so that the key that wakes the saver goes to it and not to the pane below.
    focus = true,
    layout = rex.layout.block({ flavor = M.FLAVOR, label = M.LABEL, options = block_options }),
  })
  if not result then
    return nil, err
  end
  local block_id = result.block_ids and result.block_ids[1]
  if block_id then
    -- Whoever makes a pane owns it, and a terminal's size is up to its owner. Give it up, so that
    -- the app showing it sizes it to the window at once. Kept, it would stay at 80x24 until the
    -- pointer moved over the window, and the saver would start over then.
    rex.call("session.disown_block", { session_id = session_id, block_ids = { block_id } })
  end
  return { block_id = block_id, layer_id = result.layer_id }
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
    for _, pane in ipairs(view and M.find(view) or {}) do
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

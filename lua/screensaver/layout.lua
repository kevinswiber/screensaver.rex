-- What a session's view says about savers: the ones that are showing, and where new ones go.
-- Never calls Rex.
local M = {}

-- A saver's pane is known by its label, so that the watcher, the actions, and a restarted
-- watcher all agree on which panes are savers without keeping a list anywhere.
M.LABEL = "Screensaver"

---@class ScreensaverFound
---@field block_id string
---@field layer_id? string
---@field bounds? number[] Where its layer sits.
---@field alone boolean Whether it has the layer to itself. People can split it like any other pane.

---The saver panes in a window, from back to front.
---@param window table One of the windows in what `session.view` returns.
---@return ScreensaverFound[]
local function savers_in(window)
  local found = {}
  for _, layer in ipairs(window.layers or {}) do
    if layer.kind ~= "tiled" then
      for _, block in ipairs(layer.blocks or {}) do
        if block.label == M.LABEL then
          found[#found + 1] = {
            block_id = block.block_id,
            layer_id = layer.layer_id,
            bounds = layer.bounds,
            alone = #layer.blocks == 1,
          }
        end
      end
    end
  end
  return found
end

---The saver panes in a session's view.
---@param view table As `session.view` returns it.
---@return { block_id: string, layer_id?: string, window_id: string }[]
function M.find(view)
  local found = {}
  for _, window in ipairs(view.windows or {}) do
    for _, saver in ipairs(savers_in(window)) do
      found[#found + 1] = { block_id = saver.block_id, layer_id = saver.layer_id, window_id = window.window_id }
    end
  end
  return found
end

---Whether a window has a block in it.
---@param window table One of the windows in what `session.view` returns.
---@param block_id string
---@return boolean
function M.has(window, block_id)
  for _, layer in ipairs(window.layers or {}) do
    for _, block in ipairs(layer.blocks or {}) do
      if block.block_id == block_id then
        return true
      end
    end
  end
  return false
end

---@class ScreensaverSpot
---@field bounds number[] Where a saver goes, as { x, y, width, height } fractions of the window.
---@field focus boolean Whether the saver here gets the focus.
---@field block_id? string The pane that the saver covers, where it covers just one.

---Whether two places are the same, give or take what a fraction loses on its way through Rex.
---@param a number[]
---@param b number[]
---@return boolean
local function same(a, b)
  for index = 1, 4 do
    if math.abs(a[index] - b[index]) > 0.001 then
      return false
    end
  end
  return true
end

---Add a spot for each pane under a layout's node, but for the savers there.
---@param spots ScreensaverSpot[]
---@param node any A node of a layer's layout. An empty layer has none.
---@param bounds number[] The part of each pane to cover.
---@param focused? string The block with the focus.
---@param savers table<string, boolean> The blocks that are savers.
local function add_panes(spots, node, bounds, focused, savers)
  if type(node) ~= "table" then
    return
  end
  if type(node.split) == "table" then
    add_panes(spots, node.split.before, bounds, focused, savers)
    add_panes(spots, node.split.after, bounds, focused, savers)
  elseif node.block_id and not savers[node.block_id] then
    local rect = node.rect
    local x, y = rect[1] + bounds[1] * rect[3], rect[2] + bounds[2] * rect[4]
    spots[#spots + 1] = {
      -- Fractions that add up to a hair more than 1 wouldn't fit inside the window.
      bounds = { x, y, math.min(bounds[3] * rect[3], 1 - x), math.min(bounds[4] * rect[4], 1 - y) },
      focus = node.block_id == focused,
      block_id = node.block_id,
    }
  end
end

---@param window table One of the windows in what `session.view` returns.
---@param savers ScreensaverFound[]
---@return string? block_id The floating pane that is zoomed, which is in front of everything.
local function in_front(window, savers)
  local zoomed = window.zoomed_block_id
  if zoomed == window.tiled_zoomed_block_id then
    return nil
  end
  for _, saver in ipairs(savers) do
    if saver.block_id == zoomed then
      return nil
    end
  end
  return zoomed
end

---A spot over each pane that can be seen in a window, from back to front, whether or not a saver
---is there.
---@param window table One of the windows in what `session.view` returns.
---@param bounds number[] The part of each pane to cover.
---@param opening? boolean Whether this is for savers that are about to open. One of them takes the
---  focus, and Rex ends a floating pane's zoom then.
---@return ScreensaverSpot[]
local function panes_in(window, bounds, opening)
  local found, savers = savers_in(window), {}
  for _, saver in ipairs(found) do
    savers[saver.block_id] = true
  end
  local focused, tile, front = window.focused_block_id, window.tiled_zoomed_block_id, in_front(window, found)
  if front and not opening then
    return { { bounds = bounds, focus = true, block_id = front } }
  end
  local spots = {}
  for _, layer in ipairs(window.layers or {}) do
    if layer.kind == "tiled" and tile then
      -- A zoomed tile hides the others, and floating panes stay in front of it.
      spots[#spots + 1] = { bounds = bounds, focus = tile == focused, block_id = tile }
    elseif layer.state ~= "minimized" then
      add_panes(spots, layer.layout, bounds, focused, savers)
    end
  end
  return spots
end

---Work out which spot each saver is over. There is one saver to a spot, since panes can be in the
---same place, such as a floating one right over a tile.
---@param spots ScreensaverSpot[]
---@param savers ScreensaverFound[]
---@param covers table<string, string> The pane each saver covers, by the saver's block. One that
---  isn't in it goes by where it is, and is added.
---@return table<string, ScreensaverSpot> over The spot each saver is over, by the saver's block.
---@return table<ScreensaverSpot, boolean> taken The spots that have a saver.
local function match(spots, savers, covers)
  local over, taken = {}, {}
  local function pair(known)
    for _, saver in ipairs(savers) do
      local pane = covers[saver.block_id]
      if (pane ~= nil) == known then
        for _, spot in ipairs(spots) do
          local here = known and spot.block_id == pane
            or not known and saver.bounds ~= nil and same(spot.bounds, saver.bounds)
          if here and not taken[spot] then
            over[saver.block_id], taken[spot], covers[saver.block_id] = spot, true, spot.block_id
            break
          end
        end
      end
    end
  end
  pair(true)
  pair(false)
  return over, taken
end

---Where to open savers in a window: over all of it, or over each pane, as the `cover` option says.
---None where savers are up already, unless they wake apart: then over each pane that has none.
---@param window table One of the windows in what `session.view` returns.
---@param options ScreensaverOptions
---@param covers? table<string, string> The pane each saver is known to cover. See `match`.
---@return ScreensaverSpot[] spots
---@return string? zoomed A floating pane whose zoom to end first.
function M.spots(window, options, covers)
  local savers = savers_in(window)
  if #savers > 0 and (options.wake_all or options.cover ~= "panes") then
    return {}
  end
  local panes = options.cover == "panes" and panes_in(window, options.bounds, true) or {}
  if #panes == 0 and #savers == 0 then
    return { { bounds = options.bounds, focus = true } }
  end
  local _, taken = match(panes, savers, covers or {})
  local spots, focused = {}, false
  for _, saver in ipairs(savers) do
    focused = focused or saver.block_id == window.focused_block_id
  end
  for _, spot in ipairs(panes) do
    if not taken[spot] then
      spots[#spots + 1] = spot
      focused = focused or spot.focus
    end
  end
  if not focused and #spots > 0 then
    -- Some saver has to have the focus, or the key that wakes it would go to the pane below.
    spots[1].focus = true
  end
  return spots, options.cover == "panes" and in_front(window, savers) or nil
end

---What has become of a window's savers since they opened, for savers that wake apart, since people
---work beside them: panes get resized, zoomed, and closed.
---@param window table One of the windows in what `session.view` returns.
---@param options ScreensaverOptions
---@param covers table<string, string> The pane each saver is known to cover. See `match`.
---@return { block_id: string, layer_id: string, bounds?: number[] }[] moved The savers to move, or
---  with no bounds to close, since their pane can't be seen any more.
function M.moved(window, options, covers)
  local savers, moved = savers_in(window), {}
  local over = match(panes_in(window, options.bounds), savers, covers)
  for _, saver in ipairs(savers) do
    local spot = over[saver.block_id]
    local astray = spot and saver.alone and not same(spot.bounds, saver.bounds)
    if covers[saver.block_id] and (astray or not spot) then
      moved[#moved + 1] = { block_id = saver.block_id, layer_id = saver.layer_id, bounds = spot and spot.bounds }
    end
  end
  return moved
end

return M

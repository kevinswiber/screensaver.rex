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

-- How far apart two fractions of a window can be and still be the same one, for what they lose on
-- their way through Rex.
local CLOSE = 0.001

---Whether two places are the same.
---@param a number[]
---@param b number[]
---@return boolean
local function same(a, b)
  for index = 1, 4 do
    if math.abs(a[index] - b[index]) > CLOSE then
      return false
    end
  end
  return true
end

---Where a saver over a pane goes.
---@param rect number[] Where the pane is.
---@param part number[] The part of it to cover.
---@return number[]
local function cover(rect, part)
  local x, y = rect[1] + part[1] * rect[3], rect[2] + part[2] * rect[4]
  -- Fractions that add up to a hair more than 1 wouldn't fit inside the window.
  return { x, y, math.min(part[3] * rect[3], 1 - x), math.min(part[4] * rect[4], 1 - y) }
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
    spots[#spots + 1] = {
      bounds = cover(node.rect, bounds),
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
---@return ScreensaverSpot[] spots
---@return table<ScreensaverSpot, table> layers The layer each spot's pane is in, but for a zoomed one,
---  which isn't where its layer says.
local function panes_in(window, bounds, opening)
  local found, savers = savers_in(window), {}
  for _, saver in ipairs(found) do
    savers[saver.block_id] = true
  end
  local focused, tile, front = window.focused_block_id, window.tiled_zoomed_block_id, in_front(window, found)
  if front and not opening then
    return { { bounds = bounds, focus = true, block_id = front } }, {}
  end
  local spots, layers = {}, {}
  for _, layer in ipairs(window.layers or {}) do
    if layer.kind == "tiled" and tile then
      -- A zoomed tile hides the others, and floating panes stay in front of it.
      spots[#spots + 1] = { bounds = bounds, focus = tile == focused, block_id = tile }
    elseif layer.state ~= "minimized" then
      local before = #spots
      add_panes(spots, layer.layout, bounds, focused, savers)
      for index = before + 1, #spots do
        layers[spots[index]] = layer
      end
    end
  end
  return spots, layers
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

-- The least part of a split, or of the window for a floating pane, that dragging a saver leaves.
local LEAST = 0.05

---The splits between a layout's node and a block, from the outside in.
---@param node any
---@param block_id string
---@return { node: table, side: "before"|"after" }[]? path Nil when the block isn't under the node.
local function path_to(node, block_id)
  if type(node) ~= "table" then
    return nil
  end
  if type(node.split) ~= "table" then
    return node.block_id == block_id and {} or nil
  end
  for _, side in ipairs({ "before", "after" }) do
    local path = path_to(node.split[side], block_id)
    if path then
      table.insert(path, 1, { node = node, side = side })
      return path
    end
  end
  return nil
end

---@param node table
---@return string block_id Any block under a layout's node.
local function block_under(node)
  while type(node.split) == "table" do
    node = node.split.before
  end
  return node.block_id
end

---@class ScreensaverResize A change to the panes under the savers: a border to move, as
---  `session.resize_pane` takes it, or a floating layer to put somewhere else.
---@field session_id? string For whoever makes the call.
---@field direction? "horizontal"|"vertical"
---@field before_block_id? string
---@field after_block_id? string
---@field ratio? number
---@field layer_id? string
---@field bounds? number[]

---Have a pane follow the saver over it, which someone has dragged by an edge, a corner, or its header.
---@param layer table The pane's layer.
---@param block_id string The pane.
---@param from number[] Where the saver was, over the pane.
---@param to number[] Where the saver is.
---@param part number[] The part of the pane that the saver covers.
---@param resized ScreensaverResize[] Added to.
---@return number[] bounds Where the saver goes now. A pane can't always go where its saver was
---  dragged to: a tile has no border at the edge of the window, and can't be moved elsewhere.
local function drag(layer, block_id, from, to, part, resized)
  local path = path_to(layer.layout, block_id) or {}
  local floating = layer.kind ~= "tiled"
  local whole = layer.layout.rect
  local frame, rect = { whole[1], whole[2], whole[3], whole[4] }, whole
  if path[1] then
    local last = path[#path]
    rect = last.node.split[last.side].rect
  end
  rect = { rect[1], rect[2], rect[3], rect[4] }
  for axis, direction in ipairs({ "horizontal", "vertical" }) do
    local size = axis + 2
    local low = to[axis] - from[axis]
    local high = low + to[size] - from[size]
    if math.abs(low - high) <= CLOSE then
      -- As large as before, so if anything it was moved.
      if floating and math.abs(low) > CLOSE then
        local start = math.max(0, math.min(1 - frame[size], frame[axis] + low))
        rect[axis] = rect[axis] + start - frame[axis]
        frame[axis] = start
      end
    else
      local far = math.abs(high) > math.abs(low)
      -- What the edge belongs to: the innermost split with the pane on that side of its border, or
      -- else the layer itself.
      local border
      for _, step in ipairs(path) do
        if (step.node.split.direction == "vertical") == (axis == 2) and step.side == (far and "before" or "after") then
          border = step.node
        end
      end
      if border or floating then
        local space = border and border.rect or frame
        -- The side of the border that the pane is on, which grows or shrinks away from its other end.
        local first, last = space[axis], space[axis] + space[size]
        local most = border and space[size] * (1 - LEAST) or (far and 1 - first or last)
        local least = border and space[size] * LEAST or math.min(LEAST, most)
        local held, length
        if far then
          local extent = rect[axis] + rect[size] - first
          held = (rect[axis] - first) / extent
          length = (to[axis] + to[size] - first) / (held + (part[axis] + part[size]) * (1 - held))
          length = math.max(least, math.min(most, length))
          rect[axis], rect[size] = first + held * length, (1 - held) * length
        else
          held = rect[size] / (last - rect[axis])
          length = (last - to[axis]) / (1 - part[axis] * held)
          length = math.max(least, math.min(most, length))
          rect[axis], rect[size] = last - length, held * length
        end
        if border then
          resized[#resized + 1] = {
            direction = direction,
            before_block_id = far and block_id or block_under(border.split.before),
            after_block_id = far and block_under(border.split.after) or block_id,
            ratio = far and length / space[size] or 1 - length / space[size],
          }
        else
          frame[axis], frame[size] = far and first or last - length, length
        end
      end
    end
  end
  if floating and not same(frame, whole) then
    resized[#resized + 1] = { layer_id = layer.layer_id, bounds = frame }
  end
  return cover(rect, part)
end

---What has become of a window's savers since they opened, for savers that wake apart, since people
---work beside them: panes get resized, zoomed, and closed, and so do the savers over them.
---@param window table One of the windows in what `session.view` returns.
---@param options ScreensaverOptions
---@param covers table<string, string> The pane each saver is known to cover. See `match`.
---@param places table<string, number[]> Where each saver's pane last had it, by the saver's block.
---  Kept up here. It tells a saver that was dragged from one whose pane was.
---@return { block_id: string, layer_id: string, bounds?: number[] }[] moved The savers to move, or
---  with no bounds to close, since their pane can't be seen any more.
---@return ScreensaverResize[] resized What to do first, to the panes whose savers were dragged.
function M.moved(window, options, covers, places)
  local savers, moved, resized = savers_in(window), {}, {}
  local spots, layers = panes_in(window, options.bounds)
  local over = match(spots, savers, covers)
  for _, saver in ipairs(savers) do
    local id, spot = saver.block_id, over[saver.block_id]
    local bounds = spot and spot.bounds
    if spot and saver.alone then
      local place = places[id]
      if layers[spot] and place and same(place, bounds) and not same(bounds, saver.bounds) then
        bounds = drag(layers[spot], spot.block_id, bounds, saver.bounds, options.bounds, resized)
      end
      places[id] = bounds
    end
    local astray = spot and saver.alone and not same(bounds, saver.bounds)
    if covers[id] and (astray or not spot) then
      moved[#moved + 1] = { block_id = id, layer_id = saver.layer_id, bounds = bounds }
    end
  end
  return moved, resized
end

return M

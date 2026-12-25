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
---@field layer_id? string The floating layer that pane is in. Nil for a tile.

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
        spots[index].layer_id = layer.kind ~= "tiled" and layer.layer_id or nil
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

---Which end of a saver someone moved, along one axis.
---@param from number[] Where the saver was.
---@param to number[] Where it is.
---@param axis integer 1 for across, 2 for down.
---@return "near"|"far"|"both"|nil moved
---@return boolean? alone Whether the other end is right where it was.
local function moved_end(from, to, axis)
  local near = to[axis] - from[axis]
  local far = near + to[axis + 2] - from[axis + 2]
  if math.abs(near) <= CLOSE and math.abs(far) <= CLOSE then
    return nil
  elseif math.abs(near - far) <= CLOSE / 2 then
    return "both"
  elseif math.abs(far) > math.abs(near) then
    return "far", math.abs(near) <= CLOSE
  end
  return "near", math.abs(far) <= CLOSE
end

---@class ScreensaverHold What is known of a saver that is kept over a pane.
---@field seen number[] Where it was when last looked at, or was put since. It is anywhere else only
---  when someone dragged it.
---@field from? number[] Where it was when the last drag of it began.
---@field ends? table<integer, "near"|"far"|"both"> The ends that this drag has moved, by axis.
---@field loose? boolean Whether it was dragged, and is left where it is until that seems to be over.
---@field put? boolean Whether it was put back over its pane since that drag, which may go on.
---@field focused_in? string The window that it has the focus of, when it does.

---Take note of a saver that someone may have dragged.
---@param hold ScreensaverHold
---@param to number[] Where the saver is.
---@param floating? boolean Whether it's over a floating pane, which can be moved by the header.
---@return table<integer, "near"|"far"|"both"> ends The ends that were moved, by axis.
local function dragged(hold, to, floating)
  local ends, resumed = {}, false
  for axis = 1, 2 do
    local moved = moved_end(hold.seen, to, axis)
    if moved and hold.put and not (moved == "both" and floating) then
      -- Whatever moves a pane goes by where it was when the drag began. So when a drag goes on after
      -- the saver was put back, the end that nobody touched jumps back as well. A floating pane whose
      -- ends moved alike is being moved by the header, which is a drag of its own.
      local since, alone = moved_end(hold.from, to, axis)
      if alone and since == hold.ends[axis] then
        moved, resumed = since, true
      end
    end
    ends[axis] = moved
  end
  if next(ends) then
    if not hold.loose and not resumed then
      hold.from, hold.ends = hold.seen, {}
    end
    for axis, moved in pairs(ends) do
      hold.ends[axis] = moved
    end
    hold.loose, hold.put = true, nil
  end
  -- An axis that has hardly moved is left as it was, or a slow drag would never add up to anything.
  local seen = { hold.seen[1], hold.seen[2], hold.seen[3], hold.seen[4] }
  for axis in pairs(ends) do
    seen[axis], seen[axis + 2] = to[axis], to[axis + 2]
  end
  hold.seen = seen
  return ends
end

---Have a pane follow the saver over it, which someone has dragged by an edge, a corner, or its header.
---It can't always: a tile has no border at the edge of the window, and can't be moved elsewhere.
---@param layer table The pane's layer.
---@param block_id string The pane.
---@param from number[] Where the saver belongs, over the pane as it is now.
---@param to number[] Where the saver is.
---@param ends table<integer, "near"|"far"|"both"> The ends that were moved, by axis.
---@param part number[] The part of the pane that the saver covers.
---@param resized ScreensaverResize[] Added to.
local function drag(layer, block_id, from, to, ends, part, resized)
  local path = path_to(layer.layout, block_id) or {}
  local floating = layer.kind ~= "tiled"
  local whole = layer.layout.rect
  local frame, rect = { whole[1], whole[2], whole[3], whole[4] }, whole
  if path[1] then
    local last = path[#path]
    rect = last.node.split[last.side].rect
  end
  for axis, direction in ipairs({ "horizontal", "vertical" }) do
    local size, moved = axis + 2, ends[axis]
    if moved == "both" and floating then
      frame[axis] = math.max(0, math.min(1 - frame[size], frame[axis] + to[axis] - from[axis]))
    elseif moved == "near" or moved == "far" then
      local far = moved == "far"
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
        -- How much of that side is between its other end and the pane, or is the pane. That stays.
        local held, length
        if far then
          held = (rect[axis] - first) / (rect[axis] + rect[size] - first)
          length = (to[axis] + to[size] - first) / (held + (part[axis] + part[size]) * (1 - held))
        else
          held = rect[size] / (last - rect[axis])
          length = (last - to[axis]) / (1 - part[axis] * held)
        end
        length = math.max(least, math.min(most, length))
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
end

---What has become of a window's savers since they opened, for savers that wake apart, since people
---work beside them: panes get resized, zoomed, and closed, and so do the savers over them.
---@param window table One of the windows in what `session.view` returns.
---@param options ScreensaverOptions
---@param covers table<string, string> The pane each saver is known to cover. See `match`.
---@param holds table<string, ScreensaverHold> What is known of each saver, by its block. Kept up here,
---  but for `seen` when a saver is moved, which is up to whoever moves it.
---@param settled? boolean Whether nobody has dragged a saver for a while, so that the ones that were
---  can go back over their panes. Before that they would be pulled out from under the pointer.
---@return { block_id: string, layer_id: string, bounds?: number[] }[] moved The savers to move, or
---  with no bounds to close, since their pane can't be seen any more.
---@return ScreensaverResize[] resized What to do first, to the panes whose savers were dragged.
---@return boolean dragging Whether someone dragged a saver since the last look.
function M.moved(window, options, covers, holds, settled)
  local savers, moved, resized, dragging = savers_in(window), {}, {}, false
  local spots, layers = panes_in(window, options.bounds)
  local over = match(spots, savers, covers)
  for _, saver in ipairs(savers) do
    local id, spot = saver.block_id, over[saver.block_id]
    if not spot then
      holds[id] = nil
      if covers[id] then
        moved[#moved + 1] = { block_id = id, layer_id = saver.layer_id }
      end
    elseif not saver.alone then
      -- Its layer has more in it, so what happens to that says nothing about the saver.
      holds[id] = nil
    else
      local hold = holds[id]
      if not hold then
        hold = { seen = saver.bounds }
        holds[id] = hold
      end
      hold.focused_in = id == window.focused_block_id and window.window_id or nil
      local ends = dragged(hold, saver.bounds, layers[spot] and layers[spot].kind ~= "tiled")
      if next(ends) then
        dragging = true
        if layers[spot] then
          drag(layers[spot], spot.block_id, spot.bounds, saver.bounds, ends, options.bounds, resized)
        end
      elseif settled or not hold.loose then
        local astray = not same(spot.bounds, saver.bounds)
        if hold.loose then
          hold.loose, hold.put = nil, astray
        elseif astray then
          -- The pane was moved, and that ends whatever drag there was.
          hold.put = nil
        end
        if astray then
          moved[#moved + 1] = { block_id = id, layer_id = saver.layer_id, bounds = spot.bounds }
        end
      end
    end
  end
  return moved, resized, dragging
end

return M

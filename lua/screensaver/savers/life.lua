-- Conway's Game of Life, one pixel to a cell, on a screen whose edges meet. Cells are born bright,
-- deepen in color as they age, and leave a fading trail. When a colony settles into a loop, or has
-- run for a few minutes, a new one is sown over it.
local Kit = require("screensaver.kit")

local FPS = 10
-- A colony starts as patches of random cells with room to grow into.
local PIXELS_PER_PATCH = 800
local PATCH_RADIUS = 7
local PATCH_DENSITY = 0.4
-- How long a colony that has started to repeat itself stays up, and the longest any one runs.
local LINGER_GENERATIONS = 4 * FPS
local MAX_GENERATIONS = 180 * FPS
-- Ages with a color of their own. Older cells keep the last one.
local AGES = 24
local TRAIL = 6
-- A live cell adds this to its own count and 1 to each neighbor's, so one number says both
-- whether a cell is alive and how many neighbors it has.
local SELF = 9

---@param state table
---@param screen ScreensaverScreen
local function sow(state, screen)
  local width, height = screen.columns, screen.rows * 2
  -- What the last colony leaves behind fades like any other cell that dies.
  for _, index in ipairs(state.live) do
    state.age[index] = 0
    state.fading[index] = TRAIL
  end
  state.live, state.seen, state.generation, state.ends_at = {}, {}, 0, MAX_GENERATIONS

  local hue = state.hue
  state.hue = (hue + 137) % 360
  state.colors = Kit.gradient({
    Kit.hsl(hue, 0.9, 0.9),
    Kit.hsl(hue + 15, 0.9, 0.6),
    Kit.hsl(hue + 60, 0.8, 0.45),
  }, AGES)
  state.trail = Kit.gradient({ Kit.hsl(hue + 60, 0.8, 0.06), Kit.hsl(hue + 60, 0.8, 0.22) }, TRAIL)

  for _ = 1, math.max(1, math.floor(width * height / PIXELS_PER_PATCH)) do
    local left, top = math.random(width) - PATCH_RADIUS, math.random(height) - PATCH_RADIUS
    for y = top, top + 2 * PATCH_RADIUS do
      for x = left, left + 2 * PATCH_RADIUS do
        local index = (y - 1) % height * width + (x - 1) % width + 1
        if state.age[index] == 0 and math.random() < PATCH_DENSITY then
          state.age[index], state.fading[index] = 1, nil
          state.live[#state.live + 1] = index
        end
      end
    end
  end
end

---Work out the next generation.
---@param state table
---@param width integer
---@param height integer
local function advance(state, width, height)
  local counts, age = state.counts, state.age
  local touched, total = {}, 0
  local function add(index, amount)
    local count = counts[index]
    if count == 0 then
      total = total + 1
      touched[total] = index
    end
    counts[index] = count + amount
  end
  for _, index in ipairs(state.live) do
    local x = (index - 1) % width
    local row = index - x
    local up = row > width and row - width or row + (height - 1) * width
    local down = row <= (height - 1) * width and row + width or row - (height - 1) * width
    local left, right = (x - 1) % width, (x + 1) % width
    add(index, SELF)
    add(row + left, 1)
    add(row + right, 1)
    add(up + left, 1)
    add(up + x, 1)
    add(up + right, 1)
    add(down + left, 1)
    add(down + x, 1)
    add(down + right, 1)
  end

  local live, print = {}, 0
  for _, index in ipairs(touched) do
    local count = counts[index]
    counts[index] = 0
    if count == 3 or count == SELF + 2 or count == SELF + 3 then
      age[index] = age[index] + 1
      state.fading[index] = nil
      live[#live + 1] = index
      print = print + state.marks[index]
    elseif count >= SELF then
      age[index] = 0
      state.fading[index] = TRAIL
    end
  end
  state.live = live
  state.generation = state.generation + 1

  -- The rules leave nothing to chance, so a colony that has been here before is in a loop.
  if state.seen[print] then
    state.ends_at = math.min(state.ends_at, state.generation + LINGER_GENERATIONS)
  end
  state.seen[print] = true
end

return {
  title = "Game of Life",
  fps = FPS,
  -- Only cells whose color changed are drawn.
  retained = true,
  background = 0x000000,

  start = function()
    return { hue = math.random(0, 359) }
  end,

  frame = function(screen, state)
    local width, height = screen.columns, screen.rows * 2
    if screen.resized then
      state.age, state.counts, state.fading, state.live = {}, {}, {}, {}
      -- A large random number for each cell. A colony is known by the sum of its cells' numbers,
      -- which two different colonies all but never share.
      state.marks = {}
      for index = 1, width * height do
        state.age[index], state.counts[index] = 0, 0
        state.marks[index] = math.random(0x7fffffff)
      end
      sow(state, screen)
    elseif state.generation >= state.ends_at then
      sow(state, screen)
    else
      advance(state, width, height)
    end

    local function paint(index, color)
      local x = (index - 1) % width
      screen:pixel(x + 1, (index - 1 - x) / width + 1, color)
    end
    for _, index in ipairs(state.live) do
      local age = state.age[index]
      if age <= AGES then
        paint(index, state.colors[age])
      end
    end
    for index, left in pairs(state.fading) do
      paint(index, state.trail[left])
      state.fading[index] = left > 0 and left - 1 or nil
    end
  end,
}

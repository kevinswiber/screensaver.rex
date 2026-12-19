-- Pipes that grow across the screen, turning at random. When they have covered enough of it, the
-- screen is wiped from the top and they start over.
local Kit = require("screensaver.kit")

-- Directions, clockwise from up: up, right, down, left.
local DX = { 0, 1, 0, -1 }
local DY = { -1, 0, 1, 0 }

-- The piece for a cell that a pipe enters going one way and leaves going another, as
-- JOINTS[going in][going out]. A pipe never doubles back, so those have no piece.
local JOINTS = {
  { "┃", "┏", false, "┓" },
  { "┛", "━", "┓", false },
  { false, "┗", "┃", "┛" },
  { "┗", false, "┏", "━" },
}

-- A terminal cell is about twice as tall as it is wide, so two cells sideways look as fast, and
-- as long, as one up or down.
local CELLS_PER_FRAME = { 1, 2, 1, 2 }
local STRAIGHT = { 4, 8, 4, 8 }
local CELLS_PER_PIPE = 1200
local MIN_PIPES, MAX_PIPES = 2, 8
local MIN_LENGTH, MAX_LENGTH = 60, 240
-- How much of the screen is drawn over before the pipes start again.
local FULL = 0.6
local HUE_PER_CELL = 0.6
-- The golden angle: each new pipe is a color well apart from the last few.
local HUE_PER_PIPE = 137

---@param screen ScreensaverScreen
---@param x integer
---@param y integer
---@param direction integer
---@return boolean
local function open(screen, x, y, direction)
  x, y = x + DX[direction], y + DY[direction]
  return x >= 1 and x <= screen.columns and y >= 1 and y <= screen.rows
end

---@param screen ScreensaverScreen
---@param state table
---@return table
local function new_pipe(screen, state)
  state.hue = (state.hue + HUE_PER_PIPE) % 360
  return {
    x = math.random(screen.columns),
    y = math.random(screen.rows),
    direction = math.random(4),
    hue = state.hue,
    left = math.random(MIN_LENGTH, MAX_LENGTH),
  }
end

---The way a pipe leaves its cell: mostly straight on, and never off the screen. Nil when there
---is nowhere to go.
---@param screen ScreensaverScreen
---@param pipe table
---@return integer?
local function choose(screen, pipe)
  local ahead = pipe.direction
  local straight = open(screen, pipe.x, pipe.y, ahead)
  if straight and math.random(STRAIGHT[ahead]) > 1 then
    return ahead
  end
  local side = math.random(2) == 1 and 1 or 3
  local one = (ahead - 1 + side) % 4 + 1
  local other = (one + 1) % 4 + 1
  if open(screen, pipe.x, pipe.y, one) then
    return one
  elseif open(screen, pipe.x, pipe.y, other) then
    return other
  end
  return straight and ahead or nil
end

---Draw a pipe's piece in its cell, and move it to the next one.
---@param screen ScreensaverScreen
---@param pipe table
---@return boolean alive
local function grow(screen, pipe)
  local out = choose(screen, pipe)
  local piece = out and JOINTS[pipe.direction][out] or "━"
  screen:put(pipe.x, pipe.y, piece, Kit.hsl(pipe.hue, 0.85, 0.6))
  pipe.left = pipe.left - 1
  if not out or pipe.left <= 0 then
    return false
  end
  pipe.x, pipe.y, pipe.direction = pipe.x + DX[out], pipe.y + DY[out], out
  pipe.hue = pipe.hue + HUE_PER_CELL
  return true
end

return {
  title = "Pipes",
  retained = true,
  background = 0x000000,

  start = function()
    return { hue = math.random(0, 359) }
  end,

  frame = function(screen, state)
    local area = screen.columns * screen.rows
    -- A new size forgets what was drawn, so start over on it.
    if screen.resized or (state.wiped or 0) >= screen.rows then
      state.wiped, state.drawn, state.pipes = nil, 0, {}
      for index = 1, math.max(MIN_PIPES, math.min(MAX_PIPES, math.floor(area / CELLS_PER_PIPE))) do
        state.pipes[index] = new_pipe(screen, state)
      end
    end

    if state.drawn >= area * FULL then
      state.wiped = (state.wiped or 0) + 1
      screen:put(1, state.wiped, string.rep(" ", screen.columns))
      return
    end

    for index, pipe in ipairs(state.pipes) do
      for _ = 1, CELLS_PER_FRAME[pipe.direction] do
        state.drawn = state.drawn + 1
        if not grow(screen, pipe) then
          state.pipes[index] = new_pipe(screen, state)
          break
        end
      end
    end
  end,
}

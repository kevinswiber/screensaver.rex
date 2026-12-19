-- The bouncing DVD logo. Every glyph is its own pixel of a rainbow that drifts across the logo
-- each frame, jumps to a new part of the color wheel at every wall, and sparkles on a corner hit.
local Kit = require("screensaver.kit")

local ART = {
  "██████╗ ██╗   ██╗██████╗ ",
  "██╔══██╗██║   ██║██╔══██╗",
  "██║  ██║██║   ██║██║  ██║",
  "██║  ██║╚██╗ ██╔╝██║  ██║",
  "██████╔╝ ╚████╔╝ ██████╔╝",
  "╚═════╝   ╚═══╝  ╚═════╝ ",
  "  ▄▄▄███████████████▄▄▄  ",
  " ████████ VIDEO ████████ ",
  "  ▀▀▀███████████████▀▀▀  ",
}

local ROWS = {}
for index, row in ipairs(ART) do
  ROWS[index] = Kit.glyphs(row)
end
local WIDTH, HEIGHT = #ROWS[1], #ROWS

-- A terminal cell is about twice as tall as it is wide, so half a row per column reads as 45 degrees.
local COLUMNS_PER_FRAME = 1
local ROWS_PER_FRAME = 0.5
-- Degrees of hue between neighbouring pixels, and how far the whole rainbow drifts each frame.
local HUE_PER_COLUMN = 7
local HUE_PER_ROW = 11
local HUE_PER_FRAME = 4
-- The golden angle: successive bounces land on well separated colors.
local HUE_PER_BOUNCE = 137
local FLASH_FRAMES = 24

return {
  title = "DVD",
  fps = 15,
  -- The colors are bright, so they sit on black whatever the terminal's theme is.
  background = 0x000000,

  start = function()
    return {
      dx = math.random(2) == 1 and 1 or -1,
      dy = math.random(2) == 1 and 1 or -1,
      hue = math.random(0, 359),
      flash = 0,
    }
  end,

  frame = function(screen, state)
    local max_x = math.max(0, screen.columns - WIDTH)
    local max_y = math.max(0, screen.rows - HEIGHT)
    if state.x == nil then
      state.x, state.y = math.random(0, max_x), math.random(0, max_y)
    end

    local hit_x, hit_y
    state.x, state.dx, hit_x = Kit.bounce(state.x, state.dx, max_x, COLUMNS_PER_FRAME)
    state.y, state.dy, hit_y = Kit.bounce(state.y, state.dy, max_y, ROWS_PER_FRAME)
    if hit_x or hit_y then
      state.hue = (state.hue + HUE_PER_BOUNCE) % 360
    end
    if hit_x and hit_y then
      state.flash = FLASH_FRAMES
    elseif state.flash > 0 then
      state.flash = state.flash - 1
    end

    -- A corner hit blinks the whole logo towards white every other pair of frames.
    local lightness = (state.flash > 0 and state.flash % 4 < 2) and 0.88 or 0.6
    local left, top = math.floor(state.x), math.floor(state.y)
    local drift = state.hue + screen.tick * HUE_PER_FRAME
    for y, row in ipairs(ROWS) do
      for x, glyph in ipairs(row) do
        if glyph ~= " " then
          local hue = drift + x * HUE_PER_COLUMN + y * HUE_PER_ROW
          screen:put(left + x, top + y, glyph, Kit.hsl(hue, 1, lightness))
        end
      end
    end
  end,
}

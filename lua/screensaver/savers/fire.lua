-- Flames along the bottom of the screen. The bed flares and dies down in spots, and every pixel
-- takes its heat from the ones below it and loses a little on the way up, so each flare rises as a
-- tongue of flame that flickers and tapers.
local Kit = require("screensaver.kit")

local FPS = 15
-- From the coolest that still glows to the hottest.
local COLORS = Kit.gradient({ 0x200400, 0x8A1500, 0xE04400, 0xFF9410, 0xFFD860, 0xFFF4D0 }, 18)
-- How much of the screen's height the hottest flames reach, on average.
local REACH = 0.85
-- How long a flame takes to rise the height of the screen.
local RISE_SECONDS = 3
-- The wind leans the flames a part of a pixel for each step up, back and forth.
local WIND, WIND_SECONDS = 0.35, 23

-- The bed is a row of embers this many pixels apart, each drifting toward a heat of its own that
-- it picks anew every so often.
local EMBER_PIXELS = 5
local EMBER_SECONDS = 0.7
local EMBER_DRIFT = 0.3
local COOLEST, HOTTEST = 0.3, 1.15
-- How much of a pixel's heat comes from straight below. The rest comes from a step to the side.
local STRAIGHT = 0.6

local floor, random, sin = math.floor, math.random, math.sin

---How hot the bottom edge is, pixel by pixel.
---@param state table
---@param width integer
---@return number[]
local function bed(state, width)
  local embers = state.embers
  for index = 1, floor(width / EMBER_PIXELS) + 2 do
    local ember = embers[index]
    if not ember then
      ember = { heat = 0, wanted = 0 }
      embers[index] = ember
    end
    if ember.wanted == 0 or random() < 1 / (EMBER_SECONDS * FPS) then
      ember.wanted = COOLEST + random() * (HOTTEST - COOLEST)
    end
    ember.heat = ember.heat + (ember.wanted - ember.heat) * EMBER_DRIFT
  end
  local heat = {}
  for x = 1, width do
    local at = (x - 1) / EMBER_PIXELS
    local index = floor(at)
    -- Eased, so that each ember is a round hot spot and not a peak.
    local part = at - index
    part = part * part * (3 - 2 * part)
    heat[x] = embers[index + 1].heat * (1 - part) + embers[index + 2].heat * part
  end
  return heat
end

---@param state table
---@param screen ScreensaverScreen
local function light(state, screen)
  state.heat, state.levels, state.embers = {}, {}, {}
  for index = 1, screen.columns * screen.rows * 2 do
    state.heat[index], state.levels[index] = 0, 0
  end
  -- The highest row with any heat in it. Above it there is nothing to work out.
  state.top = screen.rows * 2 + 1
end

return {
  title = "Fire",
  fps = FPS,
  -- Only pixels whose color changed are drawn.
  retained = true,
  background = 0x000000,

  start = function()
    return {}
  end,

  frame = function(screen, state)
    if screen.resized then
      light(state, screen)
    end
    local width, height = screen.columns, screen.rows * 2
    local heat, levels, hottest = state.heat, state.levels, #COLORS
    local step = math.max(1, floor(height / RISE_SECONDS / FPS + 0.5))
    local cooling = 2 * step / (REACH * height)
    local wind = WIND * sin(screen.seconds * 2 * math.pi / WIND_SECONDS)

    local base = bed(state, width)
    local top = height + 1
    -- From the top down, so that each row still reads the last frame's heat below it.
    for y = math.max(1, state.top - step), height do
      local row = (y - 1) * width
      local source, below = base, 0
      if y + step <= height then
        source, below = heat, (y + step - 1) * width
      end
      for x = 1, width do
        -- One roll does for both: which side the heat comes from, and how much is lost.
        local roll = random() * 3
        local side = floor(roll + wind) - 1
        local from = (x + side - 1) % width + 1
        local warmth = source[below + x] * STRAIGHT + source[below + from] * (1 - STRAIGHT)
        if warmth > 0 then
          warmth = math.max(0, warmth - roll % 1 * cooling)
        end
        local index = row + x
        heat[index] = warmth
        local level = 0
        if warmth > 0 then
          level = math.min(hottest, floor(warmth * hottest) + 1)
          if y < top then
            top = y
          end
        end
        if level ~= levels[index] then
          levels[index] = level
          screen:pixel(x, y, COLORS[level])
        end
      end
    end
    state.top = top
  end,
}

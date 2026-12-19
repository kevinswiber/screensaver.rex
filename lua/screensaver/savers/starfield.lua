-- Flying through stars. Each one starts dim and far off, and brightens, grows, and speeds up as it
-- comes past the edge of the screen. The closest leave a short trail.
local Kit = require("screensaver.kit")

local FPS = 20
local CELLS_PER_STAR = 16
local MIN_STARS, MAX_STARS = 10, 500
-- Depth runs from 1, far away, to 0, at the eye. A star this close has gone by.
local NEAREST = 0.04
-- Depth crossed each second. It swells and eases over SWELL_SECONDS.
local SPEED, SWELL, SWELL_SECONDS = 0.22, 0.1, 40
local TRAIL_DEPTH, TRAIL_FRAMES = 0.45, 2

---@param depth number
---@return table
local function new_star(depth)
  return {
    -- Across and down, from -1 to 1. At the far end that is exactly the screen.
    x = math.random() * 2 - 1,
    y = math.random() * 2 - 1,
    depth = depth,
    -- Mostly blue-white, and now and then a warm one.
    hue = math.random(6) == 1 and 35 or math.random(200, 250),
  }
end

---The cell a star shows in at a depth, or nil when that is off the screen.
---@param screen ScreensaverScreen
---@param star table
---@param depth number
---@return integer? column
---@return integer? row
local function project(screen, star, depth)
  local column = math.floor((star.x / depth + 1) / 2 * screen.columns) + 1
  local row = math.floor((star.y / depth + 1) / 2 * screen.rows) + 1
  if column >= 1 and column <= screen.columns and row >= 1 and row <= screen.rows then
    return column, row
  end
end

return {
  title = "Starfield",
  fps = FPS,
  background = 0x000000,

  start = function()
    return { stars = {} }
  end,

  frame = function(screen, state)
    local stars = state.stars
    local wanted = math.floor(screen.columns * screen.rows / CELLS_PER_STAR)
    wanted = math.max(MIN_STARS, math.min(MAX_STARS, wanted))
    while #stars < wanted do
      stars[#stars + 1] = new_star(NEAREST + math.random() * (1 - NEAREST))
    end
    while #stars > wanted do
      stars[#stars] = nil
    end

    local speed = (SPEED + SWELL * math.sin(screen.tick / FPS * 2 * math.pi / SWELL_SECONDS)) / FPS
    for index, star in ipairs(stars) do
      star.depth = star.depth - speed
      if star.depth < NEAREST or not project(screen, star, star.depth) then
        stars[index] = new_star(1)
      end
    end

    -- Trails first, so that no star is hidden behind another one's.
    for _, star in ipairs(stars) do
      if star.depth < TRAIL_DEPTH then
        for back = TRAIL_FRAMES, 1, -1 do
          local x, y = project(screen, star, star.depth + back * speed)
          if x and y then
            screen:put(x, y, "·", Kit.hsl(star.hue, 0.6, 0.4 / back))
          end
        end
      end
    end
    for _, star in ipairs(stars) do
      local x, y = project(screen, star, star.depth)
      if x and y then
        local near = 1 - star.depth
        local glyph = near > 0.8 and "●" or near > 0.5 and "•" or "·"
        screen:put(x, y, glyph, Kit.hsl(star.hue, 0.7, 0.15 + 0.75 * near))
      end
    end
  end,
}

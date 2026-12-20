-- Helpers for writing a saver. Plain arithmetic: never calls Rex.
--
--   local Kit = require("screensaver.kit")
local M = {}

---A color for `screen:put`, from a hue in degrees (any number, wrapped) and a saturation and
---lightness from 0 to 1.
---@param hue number
---@param saturation? number Defaults to 1.
---@param lightness? number Defaults to 0.55.
---@return integer color 0xRRGGBB
function M.hsl(hue, saturation, lightness)
  saturation = saturation or 1
  lightness = lightness or 0.55
  local h = (hue % 360) / 60
  local chroma = (1 - math.abs(2 * lightness - 1)) * saturation
  local x = chroma * (1 - math.abs(h % 2 - 1))
  local r, g, b
  if h < 1 then
    r, g, b = chroma, x, 0
  elseif h < 2 then
    r, g, b = x, chroma, 0
  elseif h < 3 then
    r, g, b = 0, chroma, x
  elseif h < 4 then
    r, g, b = 0, x, chroma
  elseif h < 5 then
    r, g, b = x, 0, chroma
  else
    r, g, b = chroma, 0, x
  end
  local floor = lightness - chroma / 2
  local function part(value)
    return math.max(0, math.min(255, math.floor((value + floor) * 255 + 0.5)))
  end
  return part(r) * 65536 + part(g) * 256 + part(b)
end

---The red, green, and blue of a color, each from 0 to 255.
---@param color integer 0xRRGGBB
---@return integer red
---@return integer green
---@return integer blue
function M.rgb(color)
  return math.floor(color / 65536) % 256, math.floor(color / 256) % 256, color % 256
end

---A list of colors that run smoothly from each stop to the next.
---@param stops integer[] Two or more colors, 0xRRGGBB.
---@param count integer How many colors to make, 2 or more. The first and last stops are the ends.
---@return integer[]
function M.gradient(stops, count)
  local colors = {}
  for index = 1, count do
    local at = (index - 1) / (count - 1) * (#stops - 1)
    local stop = math.min(math.floor(at), #stops - 2)
    local part = at - stop
    local r, g, b = M.rgb(stops[stop + 1])
    local to_r, to_g, to_b = M.rgb(stops[stop + 2])
    local function mix(from, to)
      return math.floor(from + (to - from) * part + 0.5)
    end
    colors[index] = mix(r, to_r) * 65536 + mix(g, to_g) * 256 + mix(b, to_b)
  end
  return colors
end

---One axis of a bounce: the next position within 0..max, the direction after it, and whether
---it hit a wall.
---@param position number
---@param direction integer 1 or -1
---@param max number
---@param speed number
---@return number position
---@return integer direction
---@return boolean hit
function M.bounce(position, direction, max, speed)
  -- No room to move in: stay put, and count no hits (they would recolor every frame).
  if max <= 0 then
    return 0, direction, false
  end
  local next = position + direction * speed
  if next <= 0 then
    return 0, 1, true
  end
  if next >= max then
    return max, -1, true
  end
  return next, direction, false
end

---Split text into its characters, one per terminal cell.
---@param text string UTF-8
---@return string[]
function M.glyphs(text)
  local glyphs = {}
  for glyph in text:gmatch("[\1-\127\194-\244][\128-\191]*") do
    glyphs[#glyphs + 1] = glyph
  end
  return glyphs
end

return M

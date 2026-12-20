-- The screen a saver draws on: a grid of cells, and the escape sequences that bring the
-- terminal up to date with it. Only cells that changed since the last frame are written, so
-- a saver can redraw everything each frame without flicker. Never calls Rex.
local Kit = require("screensaver.kit")

---@class ScreensaverScreen
---@field columns integer The width in cells.
---@field rows integer The height in cells.
---@field tick integer The frame being drawn, from 1.
---@field seconds number Time since the saver started, in seconds.
---@field resized boolean True on the first frame, and on the first frame after the size changes.
---@field background? integer The color behind every cell, 0xRRGGBB. Nil is the terminal's own.
---@field glyphs table<integer, string> The character drawn in each cell, by cell index.
---@field colors table<integer, integer> The color of each drawn cell.
---@field behinds table<integer, integer> The color behind a drawn cell, where it isn't the screen's.
---@field shown_glyphs table<integer, string> What the terminal shows, as of the last flush.
---@field shown_colors table<integer, integer>
---@field shown_behinds table<integer, integer>
---@field shown_background? integer
---@field repaint boolean Whether the next flush starts from a cleared terminal.
---@field sgr table<integer, string> The escape sequence for each color used so far. The ones for
---  a color behind a cell are at the color plus BEHIND.
---@field sgr_count integer
local Screen = {}
Screen.__index = Screen

local DEFAULT = -1
local SGR_LIMIT = 4096
local BEHIND = 0x1000000

-- Two pixels to a cell: one is the glyph's color, and the other the color behind it.
local UPPER, LOWER = "▀", "▄"

-- Eight dots to a cell, in one color. A braille character is U+2800 plus a bit for each dot, and
-- these are the bits, by column and then from the top down.
local DOT_BITS = { { 1, 2, 4, 64 }, { 8, 16, 32, 128 } }
local BRAILLE = {} ---@type table<integer, string> The character for each sum of bits.
local DOTS = {} ---@type table<string, integer> The sum of bits for each character.
for bits = 1, 255 do
  BRAILLE[bits] = "\226" .. string.char(160 + math.floor(bits / 64), 128 + bits % 64)
  DOTS[BRAILLE[bits]] = bits
end

---@param columns integer
---@param rows integer
---@return ScreensaverScreen
function Screen.new(columns, rows)
  local self = setmetatable({ tick = 0, seconds = 0, sgr = {}, sgr_count = 0 }, Screen)
  self:resize(columns, rows)
  return self
end

---Change the size. Everything drawn so far is forgotten, and the next flush repaints.
---@param columns integer
---@param rows integer
function Screen:resize(columns, rows)
  self.columns = math.max(1, math.floor(columns))
  self.rows = math.max(1, math.floor(rows))
  self.resized = true
  self.repaint = true
  self.glyphs, self.colors, self.behinds = {}, {}, {}
  self.shown_glyphs, self.shown_colors, self.shown_behinds = {}, {}, {}
end

---Erase every cell.
function Screen:clear()
  self.glyphs, self.colors, self.behinds = {}, {}, {}
end

---Draw text starting at a cell. Each character takes one cell, a space erases its cell, and
---whatever falls outside the screen is dropped.
---@param x number Column, from 1 at the left. A fraction is rounded down.
---@param y number Row, from 1 at the top. A fraction is rounded down.
---@param text string
---@param color? integer 0xRRGGBB, as `Kit.hsl` returns. Left out, the terminal's own text color.
function Screen:put(x, y, text, color)
  x, y = math.floor(x), math.floor(y)
  if y < 1 or y > self.rows then
    return
  end
  local base = (y - 1) * self.columns
  -- One plain character is the common case, and needs no splitting.
  local glyphs = #text == 1 and { text } or Kit.glyphs(text)
  for offset, glyph in ipairs(glyphs) do
    local column = x + offset - 1
    if column >= 1 and column <= self.columns then
      local index = base + column
      if glyph == " " then
        self.glyphs[index], self.colors[index] = nil, nil
      else
        self.glyphs[index], self.colors[index] = glyph, color or DEFAULT
      end
      self.behinds[index] = nil
    end
  end
end

---Draw one pixel. Pixels are square, and there are two to a cell, one above the other, so the
---grid is `columns` wide and twice `rows` tall. One outside the screen is dropped.
---@param x number Pixel column, from 1 at the left. A fraction is rounded down.
---@param y number Pixel row, from 1 at the top. A fraction is rounded down.
---@param color? integer 0xRRGGBB. Left out, the pixel is erased.
function Screen:pixel(x, y, color)
  x, y = math.floor(x), math.floor(y)
  if x < 1 or x > self.columns or y < 1 or y > self.rows * 2 then
    return
  end
  local row = math.floor((y - 1) / 2)
  local index = row * self.columns + x
  local glyph = self.glyphs[index]
  local top, bottom
  if glyph == UPPER then
    top, bottom = self.colors[index], self.behinds[index]
  elseif glyph == LOWER then
    bottom = self.colors[index]
  end
  if y == row * 2 + 1 then
    top = color
  else
    bottom = color
  end
  if top then
    self.glyphs[index], self.colors[index], self.behinds[index] = UPPER, top, bottom
  else
    self.glyphs[index], self.colors[index], self.behinds[index] = bottom and LOWER or nil, bottom, nil
  end
end

---Draw one dot, finer than a pixel: a cell is two dots wide and four tall, so the grid is twice
---`columns` wide and four times `rows` tall. The dots of a cell share a color, the last one drawn
---there. One outside the screen is dropped.
---@param x number Dot column, from 1 at the left. A fraction is rounded down.
---@param y number Dot row, from 1 at the top. A fraction is rounded down.
---@param color? integer 0xRRGGBB. Left out, the dot is erased.
function Screen:dot(x, y, color)
  x, y = math.floor(x) - 1, math.floor(y) - 1
  if x < 0 or x >= self.columns * 2 or y < 0 or y >= self.rows * 4 then
    return
  end
  local index = math.floor(y / 4) * self.columns + math.floor(x / 2) + 1
  local bit = DOT_BITS[x % 2 + 1][y % 4 + 1]
  local bits = DOTS[self.glyphs[index]] or 0
  local on = math.floor(bits / bit) % 2 == 1
  if color then
    bits = on and bits or bits + bit
  else
    bits = on and bits - bit or bits
    color = self.colors[index]
  end
  if bits > 0 then
    self.glyphs[index], self.colors[index], self.behinds[index] = BRAILLE[bits], color, nil
  else
    self.glyphs[index], self.colors[index], self.behinds[index] = nil, nil, nil
  end
end

---@param self ScreensaverScreen
---@param color integer
---@param offset? integer BEHIND for the color behind a cell.
---@return string
local function sgr(self, color, offset)
  if color == DEFAULT then
    return "\27[39m"
  end
  local key = color + (offset or 0)
  local text = self.sgr[key]
  if not text then
    if self.sgr_count >= SGR_LIMIT then
      self.sgr, self.sgr_count = {}, 0
    end
    text = string.format("\27[%d;2;%d;%d;%dm", offset and 48 or 38, Kit.rgb(color))
    self.sgr[key] = text
    self.sgr_count = self.sgr_count + 1
  end
  return text
end

---The escape sequences that change the terminal from the last flush to what is drawn now.
---@return string output Empty when nothing changed.
function Screen:flush()
  local out = {}
  local columns = self.columns
  local background = self.background
  if background ~= self.shown_background then
    self.repaint = true
  end
  -- Every flush ends by resetting the colors, so one with a background sets it again first.
  local lead = background and sgr(self, background, BEHIND) or ""
  if self.repaint then
    out[#out + 1] = "\27[0m" .. lead .. "\27[2J"
    lead = ""
    if background then
      -- Not every terminal clears to the background color, so fill each row with it.
      local blank = string.rep(" ", columns)
      for y = 1, self.rows do
        out[#out + 1] = string.format("\27[%d;1H", y) .. blank
      end
    end
    self.shown_glyphs, self.shown_colors, self.shown_behinds = {}, {}, {}
    self.shown_background = background
    self.repaint = false
  end
  local glyphs, colors, behinds = self.glyphs, self.colors, self.behinds
  local shown_glyphs, shown_colors, shown_behinds = self.shown_glyphs, self.shown_colors, self.shown_behinds
  -- Where the terminal's cursor is, as a cell index, and the text color and the color behind it
  -- that it writes in. Every flush ends by resetting the colors, so each one starts from the
  -- terminal's own, with the screen's background set again.
  local cursor, pen, fill = nil, DEFAULT, background
  for y = 1, self.rows do
    local base = (y - 1) * columns
    for x = 1, columns do
      local index = base + x
      local glyph, color, behind = glyphs[index], colors[index], behinds[index]
      if glyph ~= shown_glyphs[index] or color ~= shown_colors[index] or behind ~= shown_behinds[index] then
        if cursor ~= index then
          out[#out + 1] = string.format("\27[%d;%dH", y, x)
        end
        local wanted = behind or background
        if fill ~= wanted then
          out[#out + 1] = wanted and sgr(self, wanted, BEHIND) or "\27[49m"
          fill = wanted
        end
        if glyph then
          if pen ~= color then
            out[#out + 1] = sgr(self, color)
            pen = color
          end
          out[#out + 1] = glyph
        else
          -- A blank in the terminal's own text color, so that no stray color is left behind.
          if pen ~= DEFAULT then
            out[#out + 1] = sgr(self, DEFAULT)
            pen = DEFAULT
          end
          out[#out + 1] = " "
        end
        -- After the last column the cursor waits at the edge, so place it again.
        cursor = x < columns and index + 1 or nil
        shown_glyphs[index], shown_colors[index], shown_behinds[index] = glyph, color, behind
      end
    end
  end
  if #out == 0 then
    return ""
  end
  -- Synchronized output: the terminal shows the frame all at once.
  return "\27[?2026h" .. lead .. table.concat(out) .. "\27[0m\27[?2026l"
end

return Screen

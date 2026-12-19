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
---@field shown_glyphs table<integer, string> What the terminal shows, as of the last flush.
---@field shown_colors table<integer, integer>
---@field shown_background? integer
---@field repaint boolean Whether the next flush starts from a cleared terminal.
---@field sgr table<integer, string> The escape sequence for each color used so far.
---@field sgr_count integer
local Screen = {}
Screen.__index = Screen

local DEFAULT = -1
local SGR_LIMIT = 4096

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
  self.glyphs, self.colors = {}, {}
  self.shown_glyphs, self.shown_colors = {}, {}
end

---Erase every cell.
function Screen:clear()
  self.glyphs, self.colors = {}, {}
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
    end
  end
end

---@param self ScreensaverScreen
---@param color integer
---@return string
local function sgr(self, color)
  if color == DEFAULT then
    return "\27[39m"
  end
  local text = self.sgr[color]
  if not text then
    if self.sgr_count >= SGR_LIMIT then
      self.sgr, self.sgr_count = {}, 0
    end
    text = string.format("\27[38;2;%d;%d;%dm", Kit.rgb(color))
    self.sgr[color] = text
    self.sgr_count = self.sgr_count + 1
  end
  return text
end

---@param color integer
---@return string
local function paint(color)
  return string.format("\27[48;2;%d;%d;%dm", Kit.rgb(color))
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
  local lead = background and paint(background) or ""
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
    self.shown_glyphs, self.shown_colors = {}, {}
    self.shown_background = background
    self.repaint = false
  end
  local glyphs, colors = self.glyphs, self.colors
  local shown_glyphs, shown_colors = self.shown_glyphs, self.shown_colors
  -- Where the terminal's cursor is, as a cell index, and the text color it writes in. Every
  -- flush ends by resetting the colors, so each one starts from the terminal's own.
  local cursor, pen = nil, DEFAULT
  for y = 1, self.rows do
    local base = (y - 1) * columns
    for x = 1, columns do
      local index = base + x
      local glyph, color = glyphs[index], colors[index]
      if glyph ~= shown_glyphs[index] or color ~= shown_colors[index] then
        if cursor ~= index then
          out[#out + 1] = string.format("\27[%d;%dH", y, x)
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
        shown_glyphs[index], shown_colors[index] = glyph, color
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

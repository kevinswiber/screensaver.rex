-- The Matrix's digital rain: glyphs that fall in columns, bright at the head and fading up the
-- tail, and that change now and then where they hang.
local Kit = require("screensaver.kit")

local FPS = 20
-- Half-width katakana take one cell each, like the digits.
local GLYPHS = Kit.glyphs(
  "ｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ0123456789:=*+-<>"
)
local HEAD = 0xE0FFE8
-- From just behind the head to the end of the tail.
local SHADES = Kit.gradient({ 0x50FF80, 0x00C040, 0x007028, 0x002A10 }, 10)
-- Rows a second. Each column has its own, so that no drop runs into the one below it.
local MIN_SPEED, MAX_SPEED = 7, 22
-- A tail's length, and the gap behind it, as parts of the screen's height.
local MIN_TAIL, MAX_TAIL = 0.3, 0.9
local MAX_GAP = 0.8
-- One cell in this many changes its glyph each frame.
local CELLS_PER_FLICKER = 250

---@param low number
---@param high number
---@return number
local function between(low, high)
  return low + math.random() * (high - low)
end

---@param rows integer
---@param y number Where the head starts.
---@return table
local function new_drop(rows, y)
  return {
    y = y,
    tail = math.max(3, math.floor(rows * between(MIN_TAIL, MAX_TAIL))),
    gap = math.random(1, math.max(1, math.floor(rows * MAX_GAP))),
  }
end

return {
  title = "Matrix",
  fps = FPS,
  background = 0x000000,

  start = function()
    return {}
  end,

  frame = function(screen, state)
    local columns, rows = screen.columns, screen.rows
    if screen.resized then
      state.glyphs, state.columns = {}, {}
      for index = 1, columns * rows do
        state.glyphs[index] = GLYPHS[math.random(#GLYPHS)]
      end
      for x = 1, columns do
        -- The first drops come in over a few seconds, not all at once.
        state.columns[x] = { speed = between(MIN_SPEED, MAX_SPEED), new_drop(rows, -between(0, rows)) }
      end
    end

    for _ = 1, math.ceil(columns * rows / CELLS_PER_FLICKER) do
      state.glyphs[math.random(columns * rows)] = GLYPHS[math.random(#GLYPHS)]
    end

    for x, drops in ipairs(state.columns) do
      for _, drop in ipairs(drops) do
        drop.y = drop.y + drops.speed / FPS
        local head = math.floor(drop.y)
        for back = math.max(0, head - rows), math.min(drop.tail, head - 1) do
          local y = head - back
          local color = back == 0 and HEAD or SHADES[math.ceil(back / drop.tail * #SHADES)]
          screen:put(x, y, state.glyphs[(y - 1) * columns + x], color)
        end
      end
      local last = drops[#drops]
      if last.y - last.tail > last.gap then
        drops[#drops + 1] = new_drop(rows, 0)
      end
      if drops[1].y - drops[1].tail > rows then
        table.remove(drops, 1)
      end
    end
  end,
}

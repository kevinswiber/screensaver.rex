-- Reads what the terminal sends a saver: its answers to size queries, mouse reports, and
-- everything else, which is someone typing. Never calls Rex.

---@class ScreensaverInputEvent
---@field type "size"|"key"|"click"|"scroll"|"move" All but `size` are kinds the `wake` option names.
---@field rows? integer For `size`.
---@field columns? integer For `size`.
---@field x? integer For the mouse: the column, from 1.
---@field y? integer For the mouse: the row, from 1.

---@class ScreensaverInput
---@field buffer string Bytes that may be the start of a report.
local Input = {}
Input.__index = Input

---@return ScreensaverInput
function Input.new()
  return setmetatable({ buffer = "" }, Input)
end

-- A size report is ESC [ 8 ; rows ; columns t. A mouse report is ESC [ < button ; x ; y M or m.
local SIZE = "^\27%[8;(%d+);(%d+)t"
local MOUSE = "^\27%[<(%d+);(%d+);(%d+)[Mm]"
local PARTIAL = { "^\27$", "^\27%[$", "^\27%[8[%d;]*$", "^\27%[<[%d;]*$" }

---What a mouse report is about. Bit 5 of the button marks a report sent because the pointer
---moved, and bit 6 the wheel.
---@param button integer
---@return "move"|"scroll"|"click"
local function mouse_kind(button)
  if math.floor(button / 32) % 2 == 1 then
    return "move"
  end
  return math.floor(button / 64) % 2 == 1 and "scroll" or "click"
end

---@param text string
---@return boolean
local function is_partial(text)
  for _, pattern in ipairs(PARTIAL) do
    if text:find(pattern) then
      return true
    end
  end
  return false
end

---Take in bytes from the terminal, and return what they say.
---@param chunk string
---@return ScreensaverInputEvent[]
function Input:feed(chunk)
  local events = {}
  local buffer = self.buffer .. chunk
  while buffer ~= "" do
    local _, size_end, rows, columns = buffer:find(SIZE)
    local _, mouse_end, button, x, y = buffer:find(MOUSE)
    if size_end then
      events[#events + 1] = { type = "size", rows = tonumber(rows), columns = tonumber(columns) }
      buffer = buffer:sub(size_end + 1)
    elseif mouse_end then
      events[#events + 1] = { type = mouse_kind(tonumber(button) or 0), x = tonumber(x), y = tonumber(y) }
      buffer = buffer:sub(mouse_end + 1)
    elseif is_partial(buffer) then
      break
    else
      -- Anything else is a key. Which one doesn't matter, so the rest goes with it.
      events[#events + 1] = { type = "key" }
      buffer = ""
    end
  end
  self.buffer = buffer
  return events
end

---Whether bytes are waiting that may be the start of a report.
---@return boolean
function Input:pending()
  return self.buffer ~= ""
end

---Give up waiting for the rest of a report. What was held is a key after all, such as Escape
---pressed alone.
---@return ScreensaverInputEvent[]
function Input:flush()
  if self.buffer == "" then
    return {}
  end
  self.buffer = ""
  return { { type = "key" } }
end

return Input

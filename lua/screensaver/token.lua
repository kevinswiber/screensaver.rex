-- Small files that let the plugin's scripts tell each other something: which watcher is the
-- newest, and whether the savers on other hosts should still be up. Never calls Rex.
local M = {}

---@param path string
---@return string? text Nil when there is no such file.
function M.read(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

---@param path string
---@param text string
---@return boolean ok
---@return string? error
function M.write(path, text)
  local file, err = io.open(path, "w")
  if not file then
    return false, err
  end
  file:write(text)
  file:close()
  return true
end

---Text that no earlier call returned.
---@return string
function M.new()
  return string.format("%d-%d-%d", os.time(), math.floor(os.clock() * 1e6), math.random(999999999))
end

return M

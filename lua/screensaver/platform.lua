-- What differs between the operating systems Rex runs on: where a person's files are, and which
-- way the slashes go. Never calls Rex.
local M = {}

-- True on Windows, where Lua's directory separator is a backslash.
M.windows = package.config:sub(1, 1) == "\\"

---@param name string
---@return string? value Nil when the variable is unset or empty.
local function env(name)
  local value = os.getenv(name)
  return value ~= "" and value or nil
end

---A path with forward slashes, which Rex and Lua take on Windows too. Elsewhere a backslash is
---a character like any other, and the path is left as it is.
---@param path string
---@return string
function M.slashes(path)
  return M.windows and (path:gsub("\\", "/")) or path
end

---The directory a script is in, with its closing slash.
---@param source string As `debug.getinfo(1, "S").source` gives it.
---@return string
function M.directory(source)
  return (M.slashes((source:gsub("^@", ""))):gsub("[^/]+$", ""))
end

---@return string
function M.home()
  return M.slashes(M.windows and env("USERPROFILE") or env("HOME") or "")
end

---Rex's configuration directory.
---@return string
function M.config_dir()
  local base = env("XDG_CONFIG_HOME") or (M.windows and env("APPDATA")) or M.home() .. "/.config"
  return M.slashes(base) .. "/rex"
end

---Where the watcher keeps its files.
---@return string
function M.state_dir()
  local base = env("XDG_STATE_HOME")
  if not base and M.windows then
    return M.slashes(env("LOCALAPPDATA") or M.home() .. "/AppData/Local") .. "/rex/state/screensaver"
  end
  return M.slashes(base or M.home() .. "/.local/state") .. "/rex/screensaver"
end

---Windows PowerShell, which every Windows has, ready for a script as the next argument.
---@return string[]
function M.powershell()
  local root = M.slashes(env("SystemRoot") or "C:/Windows")
  return { root .. "/System32/WindowsPowerShell/v1.0/powershell.exe", "-NoProfile", "-NonInteractive", "-Command" }
end

return M

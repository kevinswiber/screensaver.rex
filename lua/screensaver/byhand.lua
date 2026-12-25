-- Savers that someone started by hand in a pane of their own: a saver's command typed at a
-- shell, or `rex do run.lua saver=dvd`. No label marks such a pane, so it is known by the program
-- in its foreground, and the watcher leaves the window it is in alone.
--
-- Rex says which process is in a terminal's foreground, but never its arguments, which can hold
-- secrets. Those are read from /proc where there is one, and from `ps` elsewhere. Windows has
-- neither, so nothing is found there.
local Layout = require("screensaver.layout")
local Pane = require("screensaver.pane")
local Platform = require("screensaver.platform")

local M = {}

---@class ScreensaverProcess A terminal's foreground process.
---@field line string Its command line, the arguments joined by spaces.
---@field name? string The file name of its executable, such as rex.
---@field argv0? string Its first argument, the program as it was started.
---@field script? string For an interpreter, the script it runs.
---@field cwd? string Its working directory.

---@param path string
---@return string
local function basename(path)
  return path:match("[^/]+$") or path
end

---What is left of a command line after the argument at its start, or nil if it starts with
---something else. A command line joins its arguments with spaces, and an argument can hold
---spaces of its own, so it is never split: the saver's command says where each argument ends.
---@param line string
---@param argument string
---@return string?
local function after(line, argument)
  if line == argument then
    return ""
  end
  if argument ~= "" and line:sub(1, #argument + 1) == argument .. " " then
    return line:sub(#argument + 2)
  end
  return nil
end

---A path with its `.` and `..` parts worked out, from a directory when it doesn't start at the
---root. Links are not followed.
---@param path string
---@param cwd? string
---@return string? resolved Nil for a path from a directory that isn't known.
local function resolve(path, cwd)
  if path:sub(1, 1) ~= "/" then
    if not cwd then
      return nil
    end
    path = cwd .. "/" .. path
  end
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return "/" .. table.concat(parts, "/")
end

---Whether what is written on a command line is an argument of a saver's command: the same text,
---or another path to the same file, such as one from the directory the program was started in.
---@param written string
---@param wanted string
---@param cwd? string
---@return boolean
local function names(written, wanted, cwd)
  if written == wanted then
    return true
  end
  return wanted:sub(1, 1) == "/" and resolve(written, cwd) == resolve(wanted)
end

---What is left of a command line after an argument of a saver's command at its start, however it
---is written, or nil if it starts with something else.
---@param line string
---@param wanted string
---@param cwd? string
---@return string?
local function after_argument(line, wanted, cwd)
  local file = basename(wanted)
  -- The argument can hold spaces, so it may end with any of the words.
  for _, past in line:gmatch("()%S+()") do
    if line:sub(past - #file, past - 1) == file and names(line:sub(1, past - 1), wanted, cwd) then
      return line:sub(past + 1)
    end
  end
  return nil
end

---What is left of a command line after the first of its arguments that is the wanted one.
---@param line string
---@param wanted string
---@param cwd? string
---@return string?
local function after_any_argument(line, wanted, cwd)
  local space = line:find("%s%S")
  while space do
    local rest = after_argument(line:sub(space + 1), wanted, cwd)
    if rest then
      return rest
    end
    space = line:find("%s%S", space + 1)
  end
  return nil
end

---What is left of a command line after the program at its start, or nil if that isn't the wanted
---one, going by its file name.
---@param line string
---@param wanted string The program in a saver's command.
---@param argv0? string The program as Rex has it, which keeps a path with spaces in it whole.
---@return string?
local function after_program(line, wanted, argv0)
  local file = basename(wanted)
  for _, program in ipairs({ wanted, argv0 or wanted, line:match("^%S+") or wanted }) do
    local rest = basename(program) == file and after(line, program) or nil
    if rest then
      return rest
    end
  end
  return nil
end

---What is left of a process's command line after the script it runs.
---@param process ScreensaverProcess
---@return string?
local function after_script(process)
  local line, script = process.line, process.script --[[@as string]]
  local rest = after_any_argument(line, script, process.cwd)
  if rest then
    return rest
  end
  -- Rex can't always read the working directory a path starts from, and a link is another path
  -- to the same file. Then it is the first word with the script's file name.
  for at, word in line:gmatch("()(%S+)") do
    if at > 1 and basename(word) == basename(script) then
      return line:sub(at + #word + 1)
    end
  end
  return nil
end

---Whether a process runs a command as it is written: the same program, going by its file name,
---with the same arguments, and any more after them.
---@param process ScreensaverProcess
---@param command string[]
---@return boolean
local function runs_as_written(process, command)
  local program = command[1]
  if not program or program == "" then
    return false
  end
  ---@param rest? string What is left of the command line after the program.
  local function with_arguments(rest)
    for index = 2, rest and #command or 0 do
      rest = rest and after_argument(rest, command[index], process.cwd)
    end
    return rest ~= nil
  end
  if with_arguments(after_program(process.line, program, process.argv0)) then
    return true
  end
  -- A script that names its interpreter in its first line runs as that interpreter's argument.
  return process.script ~= nil
    and basename(process.script) == basename(program)
    and with_arguments(after_script(process))
end

-- The options of `env` that take the argument after them.
local ENV_TAKES_NEXT = { ["-u"] = true, ["--unset"] = true, ["-C"] = true, ["--chdir"] = true, ["-P"] = true }

---The command that `env` runs, for a command that starts with it. `env` sets up the environment
---and then becomes that command, so a running saver never shows `env` or its settings.
---@param command string[]
---@return string[]? behind Nil for another command, and for an `env` whose command can't be told.
function M.behind_env(command)
  local from = 1
  while command[from] and basename(command[from]) == "env" do
    from = from + 1
    local argument = command[from]
    while argument and (argument:sub(1, 1) == "-" or argument:find("=", 2, true)) do
      if argument:match("^%-S") or argument:match("^%-%-split%-string") then
        -- The command is inside a string that `env` splits by rules of its own.
        return nil
      end
      from = from + (ENV_TAKES_NEXT[argument] and 2 or 1)
      argument = command[from]
    end
  end
  if from == 1 or not command[from] then
    return nil
  end
  local behind = {}
  for index = from, #command do
    behind[#behind + 1] = command[index]
  end
  return behind
end

---Whether a process runs a command: as it is written, or as `env` leaves it.
---@param process ScreensaverProcess
---@param command string[]
---@return boolean
function M.runs(process, command)
  if runs_as_written(process, command) then
    return true
  end
  local behind = M.behind_env(command)
  return behind ~= nil and runs_as_written(process, behind)
end

---Whether a process is `rex do run.lua`, which runs a Lua saver.
---@param process ScreensaverProcess
---@param run_script string
---@return boolean
function M.runs_lua(process, run_script)
  if process.name ~= "rex" and process.name ~= "rex.exe" then
    return false
  end
  return after_any_argument(process.line, run_script, process.cwd) ~= nil
end

---Whether a process is a saver: a command from the `savers` option, or a Lua saver.
---@param process ScreensaverProcess
---@param options ScreensaverOptions
---@param run_script? string Where run.lua is. Defaults to this plugin's.
---@return boolean
function M.is_saver(process, options, run_script)
  if M.runs_lua(process, run_script or Pane.run_script) then
    return true
  end
  for _, entry in pairs(options.savers) do
    if type(entry) == "table" and entry.command and M.runs(process, entry.command) then
      return true
    end
  end
  return false
end

---The blocks that can be seen in a session's active window and aren't savers' own panes. A zoomed
---tile hides the other tiles, and a zoomed floating pane hides everything else.
---@param view table As `session.view` returns it.
---@param host_id? string This server's. Blocks that run on another host are left out, since
---  their processes can't be read from here.
---@return string[] block_ids
function M.blocks(view, host_id)
  local savers = {}
  for _, pane in ipairs(Layout.find(view)) do
    savers[pane.block_id] = true
  end
  local found = {}
  for _, window in ipairs(view.windows or {}) do
    local active = window.window_id == view.active_window_id
    local tile, front = window.tiled_zoomed_block_id, window.zoomed_block_id
    if front == tile or savers[front] then
      front = nil
    end
    for _, layer in ipairs(active and window.layers or {}) do
      for _, block in ipairs(layer.state ~= "minimized" and layer.blocks or {}) do
        local id = block.block_id
        local seen = front == nil and not (layer.kind == "tiled" and tile and id ~= tile) or id == front
        local here = not (host_id and block.host_id) or block.host_id == host_id
        if seen and here and id and not savers[id] then
          found[#found + 1] = id
        end
      end
    end
  end
  return found
end

---The command lines in what `ps -o pid= -o args=` prints.
---@param text string
---@return table<string, string> lines By process ID.
function M.parse_ps(text)
  local lines = {}
  for row in text:gmatch("[^\r\n]+") do
    local pid, line = row:match("^%s*(%d+)%s+(.-)%s*$")
    if pid and line ~= "" then
      lines[pid] = line
    end
  end
  return lines
end

---A command line from the text of /proc/PID/cmdline, where a zero byte ends each argument.
---@param text string
---@return string
function M.parse_cmdline(text)
  local bytes = {}
  for index = 1, #text do
    local byte = text:byte(index)
    bytes[index] = byte == 0 and " " or string.char(byte)
  end
  return (table.concat(bytes):gsub("%s+$", ""))
end

---The command lines of processes on this machine.
---@param pids integer[]
---@param exec ScreensaverExec `rex.exec`.
---@param open? fun(path: string, mode: string): file*? `io.open`.
---@return table<string, string> lines By process ID. A process that can't be read has none.
function M.command_lines(pids, exec, open)
  local lines, rest = {}, {}
  for _, pid in ipairs(pids) do
    local id = string.format("%d", pid)
    local file = (open or io.open)("/proc/" .. id .. "/cmdline", "rb")
    local text = file and file:read("*a")
    if file then
      file:close()
    end
    if text and text ~= "" then
      lines[id] = M.parse_cmdline(text)
    else
      rest[#rest + 1] = id
    end
  end
  if #rest > 0 then
    local argv = { "/bin/ps", "-ww", "-o", "pid=", "-o", "args=", "-p", table.concat(rest, ",") }
    local result = exec(argv, { timeout = 5, stderr = false })
    for pid, line in pairs(M.parse_ps(result and result.stdout or "")) do
      lines[pid] = line
    end
  end
  return lines
end

---The sessions whose active window shows a saver that someone started by hand.
---@param session_ids string[]
---@param options ScreensaverOptions
---@param exec ScreensaverExec `rex.exec`.
---@return table<string, boolean> by_hand By session ID.
function M.sessions(session_ids, options, exec)
  local by_hand = {}
  if Platform.windows then
    return by_hand
  end
  local status = rex.call("server.status")
  local host_id = status and status.host_id
  local pids, running = {}, {}
  for _, session_id in ipairs(session_ids) do
    local view = rex.call("session.view", { session_id = session_id })
    for _, block_id in ipairs(view and M.blocks(view, host_id) or {}) do
      -- Fails for a block that isn't a terminal, which has no such method.
      local result = rex.call("com.superlogical.terminal.process", { session_id = session_id, block_id = block_id })
      local process = result and result.foreground
      if process and process.pid then
        pids[#pids + 1] = process.pid
        running[#running + 1] = { session_id = session_id, process = process }
      end
    end
  end
  if #pids == 0 then
    return by_hand
  end
  local lines = M.command_lines(pids, exec)
  for _, entry in ipairs(running) do
    local process = entry.process
    process.line = lines[string.format("%d", process.pid)]
    if process.line and M.is_saver(process, options) then
      by_hand[entry.session_id] = true
    end
  end
  return by_hand
end

return M

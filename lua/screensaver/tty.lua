-- Gets the terminal out of the way of a saver: nothing typed is echoed or held back for a whole
-- line, and every byte comes through as it arrives. Rex's Lua can't do that to a terminal, so a
-- program that shares the saver's terminal does.
local Platform = require("screensaver.platform")

local M = {}

-- Prints R once the terminal is ready, then everything the terminal sends.
local READ = "stty raw -echo < /dev/tty && printf R && exec cat /dev/tty"

-- The same for a Windows console. 0x280 has it send keys and the mouse the way other terminals
-- do, with no echo and no waiting for a line. 0xD has it draw escape sequences. 65001 is UTF-8.
-- After the R come the modes it had and a space.
local WINDOWS_CONSOLE = [[
$ErrorActionPreference = 'Stop'
Add-Type -Namespace Screensaver -Name Console -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr a, uint how, uint flags, IntPtr b);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr handle, out uint mode);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr handle, uint mode);
[DllImport("kernel32.dll")] public static extern bool SetConsoleCP(uint page);
[DllImport("kernel32.dll")] public static extern bool SetConsoleOutputCP(uint page);
[DllImport("kernel32.dll")]
public static extern bool ReadFile(IntPtr handle, byte[] buffer, uint size, out uint read, IntPtr overlapped);
'@
$none = [IntPtr]::Zero
$in = [Screensaver.Console]::CreateFileW('CONIN$', 3221225472, 3, $none, 3, 0, $none)
$out = [Screensaver.Console]::CreateFileW('CONOUT$', 3221225472, 3, $none, 3, 0, $none)
]]
local WINDOWS_READ = WINDOWS_CONSOLE
  .. [[
$was_in = 0; $was_out = 0
[void][Screensaver.Console]::GetConsoleMode($in, [ref]$was_in)
[void][Screensaver.Console]::GetConsoleMode($out, [ref]$was_out)
[void][Screensaver.Console]::SetConsoleCP(65001)
[void][Screensaver.Console]::SetConsoleOutputCP(65001)
if (-not [Screensaver.Console]::SetConsoleMode($in, 0x280)) { throw 'this is not a console' }
[void][Screensaver.Console]::SetConsoleMode($out, 0xD)
$stdout = [Console]::OpenStandardOutput()
$ready = [Text.Encoding]::ASCII.GetBytes("R$was_in,$was_out ")
$stdout.Write($ready, 0, $ready.Length); $stdout.Flush()
$buffer = New-Object byte[] 4096; $read = 0
while ([Screensaver.Console]::ReadFile($in, $buffer, 4096, [ref]$read, $none) -and $read) {
  $stdout.Write($buffer, 0, $read); $stdout.Flush()
}
]]
local WINDOWS_RESTORE = WINDOWS_CONSOLE
  .. [[
[void][Screensaver.Console]::SetConsoleMode($in, %d)
[void][Screensaver.Console]::SetConsoleMode($out, %d)
]]

---@param script string
---@return string[]
local function powershell(script)
  local argv = Platform.powershell()
  argv[#argv + 1] = script
  return argv
end

---The program that prints R, then what the terminal sends.
---@return string[]
function M.reader()
  return Platform.windows and powershell(WINDOWS_READ) or { "/bin/sh", "-c", READ }
end

---The program that prints how the terminal is set up. Nil on Windows, where the reader says it.
---@return string[]?
function M.save()
  return not Platform.windows and { "/bin/sh", "-c", "stty -g < /dev/tty" } or nil
end

---Take the reader's first words off what it printed.
---@param chunk string
---@return string rest What the terminal sent.
---@return string? mode How the terminal was set up, where the reader says.
function M.ready(chunk)
  local mode, rest = chunk:match("^R(%d+,%d+) (.*)$")
  if mode then
    return rest, mode
  end
  return (chunk:gsub("^R", "", 1))
end

---The program that sets the terminal up the way it was.
---@param mode string From `save` or `ready`.
---@return string[]?
function M.restore(mode)
  if not Platform.windows then
    return { "/bin/sh", "-c", 'stty "$1" < /dev/tty', "sh", mode }
  end
  local input, output = mode:match("^(%d+),(%d+)$")
  return input and powershell(WINDOWS_RESTORE:format(tonumber(input), tonumber(output))) or nil
end

return M

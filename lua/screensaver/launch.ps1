# Starts the watcher on Windows, for init.lua. The config may not wait on a command, so
# everything slow happens here, after setup() has returned.
$ErrorActionPreference = 'Stop'
$state = $env:SCREENSAVER_STATE
[void][IO.Directory]::CreateDirectory($state)
function Find-Rex {
  if ($env:SCREENSAVER_REX) { return $env:SCREENSAVER_REX }
  # The server that loaded the config started this, and the CLI is the same program.
  $parent = (Get-CimInstance Win32_Process -Filter "ProcessId = $PID").ParentProcessId
  $path = (Get-Process -Id $parent -ErrorAction SilentlyContinue).Path
  if ($path -and [IO.Path]::GetFileName($path) -eq 'rex.exe') { return $path }
  foreach ($dir in $env:REX_BIN_DIR, "$env:ProgramFiles\Rex Server", "$env:LOCALAPPDATA\Superlogical\Rex\bin") {
    if ($dir -and [IO.File]::Exists("$dir\rex.exe")) { return "$dir\rex.exe" }
  }
  return (Get-Command rex.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Path
}
$rex = Find-Rex
if (-not $rex) {
  [IO.File]::AppendAllText("$state/watcher.log", "screensaver: can't find the rex CLI; set the rex_cli option`n")
  exit 1
}
# Quotes in an argument don't survive Start-Process, so the arguments go in a file.
[IO.File]::WriteAllText($env:SCREENSAVER_ARGS_FILE, $env:SCREENSAVER_ARGS)
[IO.File]::WriteAllText("$state/watcher.token", $env:SCREENSAVER_TOKEN)
$env:SCREENSAVER_REX = $rex
$line = '--autostart=false do "{0}" --all --args "@{1}"' -f $env:SCREENSAVER_WATCH, $env:SCREENSAVER_ARGS_FILE
Start-Process -FilePath $rex -ArgumentList $line -WindowStyle Hidden

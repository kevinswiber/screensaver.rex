# Tells a Rex server that runs as a Windows service how long you have been idle. A service isn't
# on your desktop, so it can't see for itself. Run this once, signed in as yourself:
#
#   powershell -ExecutionPolicy Bypass -File windows\idle-reporter.ps1
#
# It starts a reporter, now and each time you sign in, that keeps your idle time in idle.txt in
# the plugin's state directory. Nothing else is recorded: not what you type, nor where.
#
#   -StateDir DIR   the state_dir option, if you set it
#   -Remove         stop the reporter, and don't start it at sign-in any more
param([string]$StateDir, [switch]$Remove)
$ErrorActionPreference = 'Stop'
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$name = 'screensaver.rex idle reporter'

if (-not $StateDir) {
  $StateDir = if ($env:XDG_STATE_HOME) { "$env:XDG_STATE_HOME\rex\screensaver" } else { "$env:LOCALAPPDATA\rex\state\screensaver" }
}
$report = Join-Path $StateDir 'idle.txt'
$script = (Resolve-Path (Join-Path $PSScriptRoot '..\lua\screensaver\idle.ps1')).Path

# One reporter is enough, and an update should replace the one that is running.
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
  Where-Object { $_.CommandLine -and $_.CommandLine.Contains("-Report `"$report`"") } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

if ($Remove) {
  Remove-ItemProperty -Path $key -Name $name -ErrorAction SilentlyContinue
  Remove-Item $report -ErrorAction SilentlyContinue
  'The idle reporter is off.'
  exit 0
}
if ((Get-Process -Id $PID).SessionId -eq 0) {
  throw 'Run this from your own desktop, not over SSH or from a service.'
}
[void][IO.Directory]::CreateDirectory($StateDir)
$powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$arguments = '--headless "{0}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{1}" -Report "{2}"' -f $powershell, $script, $report
New-ItemProperty -Path $key -Name $name -Value "conhost.exe $arguments" -PropertyType String -Force | Out-Null
Start-Process conhost.exe -ArgumentList $arguments -WindowStyle Hidden
"Reporting idle time to $report, now and at each sign-in."

# Run the plugin for real on Windows, in a scratch Rex server: start savers, wake them, and let
# the watcher start and close them from a made-up idle clock. The shorter counterpart of
# tests/integration.sh.
#
#   pwsh tests\integration.ps1 [-Rex C:\path\to\rex.exe]
#
# Starts a Rex server of its own (its pipe, state, and config are in a temp directory) with
# tests/config.lua as its config, which loads this checkout, and a second one that stands in for
# another host. It never talks to your own server.
param([string]$Rex = "$env:ProgramFiles\Rex Server\rex.exe")
$root = (Split-Path $PSScriptRoot -Parent).Replace('\', '/')
$base = (Join-Path ([IO.Path]::GetTempPath()) "screensaver-test-$PID").Replace('\', '/')
$state = "$base/state/rex/screensaver"
$idle = "$base/idle"
$esc = [char]27
# What rex prints is UTF-8.
$was_encoding = [Console]::OutputEncoding
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$script:checks = 0
$script:failures = 0

# wait_for SECONDS { CONDITION }: whether it came true in time.
function wait_for([double]$seconds, [scriptblock]$condition) {
  $until = (Get-Date).AddSeconds($seconds)
  do {
    if (& $condition) { return $true }
    Start-Sleep -Milliseconds 150
  } while ((Get-Date) -lt $until)
  return $false
}
function expect([string]$what, $got, $wanted) {
  $script:checks++
  if ("$got" -cne "$wanted") {
    $script:failures++
    Write-Host "FAIL $what`n     expected: $wanted`n     got:      $got"
  }
}
function expect_match([string]$what, $got, [string]$text) {
  $script:checks++
  if (-not "$got".Contains($text)) {
    $script:failures++
    Write-Host "FAIL $what`n     expected text containing: $text`n     got: $got"
  }
}
function rex { & $Rex --autostart=false @args 2>$null }
function act { rex --timeout 20s do -s $session -b $shell @args --json | ConvertFrom-Json }
function view { rex api call -s $session session.view | ConvertFrom-Json }
function savers_in($view) {
  @($view.windows.layers | Where-Object kind -ne 'tiled' | ForEach-Object { $_.blocks } |
      Where-Object label -eq 'Screensaver' | ForEach-Object block_id)
}
function savers { savers_in (view) }
function savers_there { savers_in (rex -S $other api call -s $there session.view | ConvertFrom-Json) }
function until_there([int]$count) { wait_for 15 { @(savers_there).Count -eq $count } | Out-Null }
function screen_there { (rex -S $other capture -s $there -b @(savers_there)[0]) -join "`n" }
# start_server NAME CONFIG: start a scratch server in its own directory, and wait until it answers.
function start_server([string]$name, [string]$config) {
  $env:REX_RUNTIME_DIR = "$base/$name/run"
  New-Item -ItemType Directory -Force $env:REX_RUNTIME_DIR | Out-Null
  $process = Start-Process $Rex -PassThru -WindowStyle Hidden -RedirectStandardError "$base/$name/log" `
    -RedirectStandardOutput "$base/$name/out" -ArgumentList @('server', 'run', '--restore=false',
    '--state-dir', "`"$base/$name/state`"", '--config', "`"$config`"")
  $up = wait_for 20 { rex api call server.status | Out-Null; $LASTEXITCODE -eq 0 }
  if (-not $up) { throw "a scratch Rex server did not start:`n$(Get-Content "$base/$name/log" -Raw)" }
  $process
}
function focused {
  $view = view
  ($view.windows | Where-Object window_id -eq $view.active_window_id).focused_block_id
}
function screen([string]$block) { (rex capture -s $session -b $block) -join "`n" }
function shows([string]$block, [string]$text) { wait_for 15 { (screen $block).Contains($text) } | Out-Null }
function send([string]$block, [string]$text) { rex send -s $session -b $block $text | Out-Null }
function until_count([int]$count) { wait_for 15 { (savers).Count -eq $count } | Out-Null }
function watchers {
  @(Get-CimInstance Win32_Process -Filter "Name = 'rex.exe'" |
      Where-Object { $_.CommandLine -and $_.CommandLine.Contains('watch.lua') -and $_.CommandLine.Contains($base) })
}
function log { (Get-Content "$state/watcher.log" -ErrorAction SilentlyContinue) -join "`n" }
function here { (Get-Item $idle).LastWriteTime = Get-Date }
function away { (Get-Item $idle).LastWriteTime = Get-Date '2000-01-01' }

New-Item -ItemType Directory -Force "$base/savers" | Out-Null
Set-Content "$base/empty.lua" ''
Set-Content $idle ''
Set-Content "$base/savers/pulse.lua" @'
return {
  fps = 10,
  frame = function(screen)
    screen:put(2, 2, "pulse " .. screen.columns .. "x" .. screen.rows, 0xFFFFFF)
  end,
}
'@
Set-Content "$base/savers/broken.lua" 'return { frame = function() error("boom") end }'

# Never act on the caller's own Rex session, block, or client.
$was = @{}
$set = @{
  REX_BLOCK = $null; REX_SESSION = $null; REX_CLIENT = $null; REX_CONFIG = $null; REX_SERVER = $null
  REX_RUNTIME_DIR = "$base/here/run"; SCREENSAVER_TEST_HOST = $null; REX_AUTOSTART = '0'; XDG_STATE_HOME = "$base/state"; XDG_CONFIG_HOME = "$base/config"
  SCREENSAVER_TEST_IDLE_FILE = $idle; SCREENSAVER_TEST_SAVERS = "$base/savers"; SCREENSAVER_TEST_WAKE_FILE = "$base/wake"
}
foreach ($name in $set.Keys) {
  $was[$name] = [Environment]::GetEnvironmentVariable($name)
  [Environment]::SetEnvironmentVariable($name, $set[$name])
}
$server = $null
$host_server = $null
try {
  $host_server = start_server 'other' "$base/empty.lua"
  $other = (rex whoami --json | ConvertFrom-Json).endpoint
  # Not through the function above: PowerShell keeps a function's `--` for itself.
  $there = (& $Rex --autostart=false new other-host --shell=none --json -- cmd.exe /d | ConvertFrom-Json).session_id
  $env:SCREENSAVER_TEST_HOST = $other
  $server = start_server 'here' "$root/tests/config.lua"
  $made = & $Rex --autostart=false new screensaver-test --shell=none --json -- cmd.exe /d | ConvertFrom-Json
  $session = $made.session_id
  $shell = $made.initial_windows[0].block_ids[0]

  # The watcher starts with the server.
  wait_for 20 { (log).Contains('watching:') } | Out-Null
  expect 'the config load starts one watcher' (watchers).Count 1
  expect_match 'the watcher reads the idle command' (log) 'watching: idle command'
  expect 'and its arguments file is gone' @(Get-ChildItem "$state/watcher-*.json").Count 0

  $list = (act screensaver_list).savers | ForEach-Object { "$($_.name):$($_.source)" }
  expect "list has what ships, the directory's savers, and the option's" ($list -join ',') `
    'broken:dir,clock:option,dvd:builtin,fire:builtin,life:builtin,matrix:builtin,pipes:builtin,pulse:dir,starfield:builtin'

  # By hand.
  here
  $block = (act screensaver_start).block_id
  expect 'start opens one floating saver pane' (savers) $block
  expect 'the saver has the focus' (focused) $block
  shows $block 'VIDEO'
  expect_match 'the DVD logo is on screen' (screen $block) 'VIDEO'
  expect 'a second start keeps the saver that is showing' (act screensaver_start).already 'True'
  here
  Start-Sleep 1
  send $block 'x'
  until_count 0
  expect 'a key closes the saver' (savers).Count 0
  expect 'and the focus goes back to the pane below' (focused) $shell

  $drawn = [ordered]@{
    pipes = [string][char]0x2501; starfield = [string][char]0x2022; fire = [string][char]0x2580; life = [string][char]0x2580
    matrix = [string][char]0xFF71; pulse = 'pulse 80x24'; broken = 'broken failed'; clock = (Get-Date -Format 'yyyy-')
  }
  foreach ($name in $drawn.Keys) {
    here
    $block = (act screensaver_start "name=$name").block_id
    shows $block $drawn[$name]
    expect_match "$name is on screen" (screen $block) $drawn[$name]
    act screensaver_stop | Out-Null
    until_count 0
    expect "stop closes $name" (savers).Count 0
  }

  # Idle.
  away
  until_count 1
  expect 'going idle starts a saver' (savers).Count 1
  until_there 1
  expect 'and one on another host' @(savers_there).Count 1
  wait_for 15 { (screen_there).Contains('VIDEO') } | Out-Null
  expect_match 'which draws there' (screen_there) 'VIDEO'
  $block = @(savers)[0]
  shows $block 'VIDEO'
  # A saver takes no notice of input in its first second.
  Start-Sleep 1
  send $block "$esc[<35;10;10M$esc[<35;11;10M"
  Start-Sleep 1
  expect 'a nudge of the pointer leaves the saver up' (savers).Count 1
  send $block "$esc[<35;30;15M"
  until_count 0
  expect 'a moved pointer closes it' (savers).Count 0
  until_there 0
  expect 'and the one on the other host' @(savers_there).Count 0
  Start-Sleep 5
  expect "a saver that was closed doesn't come straight back" (savers).Count 0
  here
  Start-Sleep 6
  away
  until_count 1
  expect 'it comes back after the person has been and gone' (savers).Count 1
  until_there 1
  wait_for 15 { (screen_there).Contains('VIDEO') } | Out-Null
  Start-Sleep 1
  rex -S $other send -s $there -b @(savers_there)[0] 'x' | Out-Null
  until_there 0
  expect 'a key closes the saver on the other host' @(savers_there).Count 0
  until_count 0
  expect 'and that closes the one here' (savers).Count 0
  here
  Start-Sleep 6
  away
  until_count 1
  Start-Sleep 3
  here
  until_count 0
  expect 'coming back closes it, with no key in the saver' (savers).Count 0

  # A reload replaces the watcher rather than adding one.
  here
  rex config reload | Out-Null
  wait_for 40 { (log).Contains('replaced by a newer watcher') -and (watchers).Count -eq 1 } | Out-Null
  expect 'after a reload there is still one watcher' (watchers).Count 1
  expect_match 'the one before it stood down' (log) 'replaced by a newer watcher'

  # The watcher doesn't outlive its server.
  rex api call server.stop | Out-Null
  wait_for 15 { (watchers).Count -eq 0 } | Out-Null
  expect 'the watcher stops when the server does' (watchers).Count 0
} catch {
  $script:failures++
  Write-Host "FAIL $_"
} finally {
  if ($script:failures) { Write-Host "the watcher's log:`n$(log)" }
  if ($host_server -and $other) { rex -S $other api call server.stop | Out-Null }
  if ($server -and -not $server.HasExited) { rex api call server.stop | Out-Null }
  foreach ($process in $host_server, $server) {
    if ($process -and -not $process.WaitForExit(10000)) { $process.Kill() }
  }
  watchers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  [Console]::OutputEncoding = $was_encoding
  foreach ($name in $was.Keys) { [Environment]::SetEnvironmentVariable($name, $was[$name]) }
  Remove-Item -Recurse -Force $base -ErrorAction SilentlyContinue
}
$version = & $Rex version | Select-Object -First 1
if ($script:failures) {
  Write-Host "integration: $($script:failures) of $($script:checks) checks failed ($version)"
  exit 1
}
Write-Host "PASS integration: $($script:checks) checks ($version)"

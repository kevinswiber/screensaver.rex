#!/bin/sh
# Run the plugin for real, in a scratch Rex server: start savers, wake them, and let the
# watcher start and close them from a made-up idle clock.
#
#   tests/integration.sh
#
# Starts a Rex server of its own (temp socket, state, HOME, and XDG dirs) with tests/config.lua
# as its config, which loads this checkout. It never talks to your own Rex server, and no Rex
# app is attached, so nothing appears on your screen. Needs `rex` and `jq` on PATH; set
# SCREENSAVER_TEST_REX to pick another rex binary.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
rex_bin=${SCREENSAVER_TEST_REX:-rex}
base=
server_pid=
host_pid=
app_pid=
failures=0
checks=0

for tool in "$rex_bin" jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "integration: $tool is not on PATH" >&2
    exit 1
  fi
done

rex_() {
  "$rex_bin" --autostart=false "$@"
}

# The second server, which stands in for another host.
on_host() {
  REX_SERVER=$host rex_ "$@"
}

# The watchers this test's server started: their arguments name the scratch directory.
watchers() {
  pgrep -f "watch.lua --all .*$base" 2>/dev/null
}

cleanup() {
  trap '' INT TERM HUP PIPE
  if [ -n "$server_pid" ]; then
    rex_ api call server.stop >/dev/null 2>&1
    i=0
    while kill -0 "$server_pid" 2>/dev/null && [ $i -lt 50 ]; do
      sleep 0.1
      i=$((i + 1))
    done
    kill "$server_pid" 2>/dev/null
    wait "$server_pid" 2>/dev/null
  fi
  if [ -n "$host_pid" ]; then
    on_host api call server.stop >/dev/null 2>&1
    kill "$host_pid" 2>/dev/null
    wait "$host_pid" 2>/dev/null
  fi
  [ -z "$app_pid" ] || kill "$app_pid" 2>/dev/null
  if [ -n "$base" ]; then
    for pid in $(watchers); do
      kill "$pid" 2>/dev/null
    done
    rm -rf "$base"
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

# Never act on the caller's own Rex session, block, or client.
unset REX_BLOCK REX_SESSION REX_CLIENT REX_CONFIG

# A Unix socket path must fit in about 100 bytes, so not under a long TMPDIR.
base=$(mktemp -d /tmp/screensaver-test.XXXXXX) || exit 1
mkdir -p "$base/home/work" "$base/xdg/config" "$base/xdg/data" "$base/xdg/state" "$base/savers"
idle_file=$base/idle
state=$base/xdg/state/rex/screensaver

# A saver of the person's own, in the directory the dir option names.
cat > "$base/savers/pulse.lua" <<'SAVER'
local Kit = require("screensaver.kit")
return {
  fps = 10,
  frame = function(screen)
    screen:put(2, 2, "pulse " .. screen.columns .. "x" .. screen.rows, Kit.hsl(screen.tick * 12))
  end,
}
SAVER
printf 'return { frame = function() error("boom") end }\n' > "$base/savers/broken.lua"

# The person is here: idle for no time at all.
here() {
  touch "$idle_file"
}

# The person left long ago.
away() {
  touch -t 200001010000 "$idle_file"
}

here
REX_SERVER="unix://$base/rex.sock"
export REX_SERVER
host="unix://$base/host.sock"

# Another host: a server of its own, whose HOME and config know nothing of this plugin.
mkdir -p "$base/host/home"
: > "$base/host/init.lua"
HOME="$base/host/home" XDG_CONFIG_HOME="$base/host/config" XDG_DATA_HOME="$base/host/data" \
  XDG_STATE_HOME="$base/host/state" REX_SERVER="$host" \
  "$rex_bin" server run --listen "$host" --state-dir "$base/host/rex" --restore=false \
  --config "$base/host/init.lua" > "$base/host.log" 2>&1 < /dev/null &
host_pid=$!
HOME="$base/home" XDG_CONFIG_HOME="$base/xdg/config" XDG_DATA_HOME="$base/xdg/data" \
  XDG_STATE_HOME="$base/xdg/state" SCREENSAVER_TEST_IDLE_FILE="$idle_file" \
  SCREENSAVER_TEST_SAVERS="$base/savers" SCREENSAVER_TEST_WAKE_FILE="$base/wake" \
  SCREENSAVER_TEST_HOST="$host" \
  "$rex_bin" server run --listen "$REX_SERVER" --state-dir "$base/state" --restore=false \
  --config "$root/tests/config.lua" > "$base/server.log" 2>&1 < /dev/null &
server_pid=$!
i=0
until rex_ api call server.status >/dev/null 2>&1; do
  if [ $i -ge 200 ] || ! kill -0 "$server_pid" 2>/dev/null; then
    echo "scratch Rex server did not start; its log:" >&2
    cat "$base/server.log" >&2
    exit 1
  fi
  sleep 0.05
  i=$((i + 1))
done

i=0
until on_host api call server.status >/dev/null 2>&1 || [ $i -ge 200 ]; do
  sleep 0.05
  i=$((i + 1))
done
there=$(on_host new other-host --cwd "$base/host/home" --shell=none --json -- /bin/sleep 3600 | jq -r .session_id)

# The terminal runs sleep, so that no shell startup file is read.
result=$(rex_ new screensaver-test --cwd "$base/home/work" --shell=none --json -- /bin/sleep 3600) || exit 1
session=$(printf '%s' "$result" | jq -r .session_id)
shell=$(printf '%s' "$result" | jq -r '.initial_windows[0].block_ids[0]')

# The saver panes in the session, one block ID per line.
savers() {
  rex_ api call -s "$session" session.view | jq -r '
    .windows[] | .layers[] | select(.kind != "tiled") | .blocks[]?
    | select(.label == "Screensaver") | .block_id'
}

saver_count() {
  savers | grep -c .
}

# The savers showing in another session.
saver_count_in() {
  rex_ api call -s "$1" session.view | jq -r '
    [.windows[] | .layers[] | select(.kind != "tiled") | .blocks[]? | select(.label == "Screensaver")]
    | length'
}

# The savers showing on the other host.
savers_there() {
  on_host api call -s "$there" session.view | jq -r '
    .windows[] | .layers[] | select(.kind != "tiled") | .blocks[]?
    | select(.label == "Screensaver") | .block_id'
}

# until_there N: wait up to 15 seconds for N savers on the other host.
until_there() {
  i=0
  while [ "$(savers_there | grep -c .)" != "$1" ] && [ $i -lt 75 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}

focused() {
  rex_ api call -s "$session" session.view | jq -r '
    .active_window_id as $active | .windows[] | select(.window_id == $active) | .focused_block_id'
}

# act ACTION [KEY=VALUE...]: run an action in the session.
act() {
  rex_ --timeout 20s do -s "$session" -b "$shell" "$@" 2>&1
}

# screen BLOCK: what the terminal shows.
screen() {
  rex_ capture -s "$session" -b "$1" 2>&1
}

# off_black BLOCK: how many rows of the terminal have a cell that isn't on a black background.
off_black() {
  rex_ capture -s "$session" -b "$1" --format=html 2>/dev/null |
    sed -e 's/<div style="display: inline;[^"]*background-color: rgb(0, 0, 0);[^"]*">[^<]*<\/div>//g' \
      -e 's/^<div style="font-family[^>]*>//' -e 's/<\/div>$//' |
    grep -c .
}

# until_count N: wait up to 15 seconds for N savers to be showing.
until_count() {
  i=0
  while [ "$(saver_count)" != "$1" ] && [ $i -lt 75 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}

# until_screen BLOCK TEXT: wait up to 10 seconds for the terminal to show TEXT.
until_screen() {
  i=0
  until screen "$1" | grep -q "$2" || [ $i -ge 50 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}

expect() {
  checks=$((checks + 1))
  if [ "$2" != "$3" ]; then
    failures=$((failures + 1))
    printf 'FAIL %s\n     expected: %s\n     got:      %s\n' "$1" "$3" "$2" >&2
  fi
}

expect_match() {
  checks=$((checks + 1))
  case "$2" in
    *"$3"*) ;;
    *)
      failures=$((failures + 1))
      printf 'FAIL %s\n     expected text containing: %s\n     got: %s\n' "$1" "$3" "$2" >&2
      ;;
  esac
}

# The watcher starts with the server.
i=0
until [ -s "$state/watcher.token" ] && [ -n "$(watchers)" ] || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "the config load starts one watcher" "$(watchers | grep -c .)" "1"
expect_match "the watcher reads the idle command" "$(cat "$state/watcher.log" 2>/dev/null)" "watching: idle command"

# The savers there are.
out=$(act screensaver_list)
expect "list has what ships, the directory's savers, and the option's" \
  "$(printf '%s' "$out" | jq -r '[.savers[] | .name + ":" + .source] | join(",")')" \
  "broken:dir,clock:option,dvd:builtin,fire:builtin,life:builtin,matrix:builtin,pipes:builtin,pulse:dir,starfield:builtin"

# The idle clock is made up, so the test has to say what a real hand would: `here` before
# anything the person does. Left alone for three seconds, the watcher takes them for gone.

# Start by hand.
here
out=$(act screensaver_start)
block=$(printf '%s' "$out" | jq -r .block_id)
expect "start reports the saver" "$(printf '%s' "$out" | jq -r .saver)" "dvd"
expect "start opens one floating saver pane" "$(savers)" "$block"
expect "the saver has the focus, so the wake key goes to it" "$(focused)" "$block"
until_screen "$block" VIDEO
expect_match "the DVD logo is on screen" "$(screen "$block")" "VIDEO"
expect "on black, in every cell" "$(off_black "$block")" "0"

out=$(act screensaver_start)
expect "a second start keeps the saver that is showing" "$(printf '%s' "$out" | jq -r .already)" "true"
expect "and opens no other" "$(saver_count)" "1"

sleep 4
expect "a saver started by hand stays up while nothing is touched" "$(saver_count)" "1"

here
rex_ send -s "$session" -b "$block" x >/dev/null 2>&1
until_count 0
expect "a key closes the saver" "$(saver_count)" "0"
expect "and the focus goes back to the pane below" "$(focused)" "$shell"

# The other savers that ship.
here
block=$(act screensaver_start name=pipes | jq -r .block_id)
until_screen "$block" "━"
expect_match "pipes are on screen" "$(screen "$block")" "━"
expect "and on black, in every cell" "$(off_black "$block")" "0"
act screensaver_stop >/dev/null
until_count 0

here
block=$(act screensaver_start name=starfield | jq -r .block_id)
until_screen "$block" "•"
expect_match "stars are on screen" "$(screen "$block")" "•"
expect "and on black too, in every cell" "$(off_black "$block")" "0"
act screensaver_stop >/dev/null
until_count 0

# draws NAME TEXT: start a saver that ships, and check that TEXT shows.
draws() {
  here
  block=$(act screensaver_start name="$1" | jq -r .block_id)
  until_screen "$block" "$2"
  expect_match "$1 is on screen" "$(screen "$block")" "$2"
  act screensaver_stop >/dev/null
  until_count 0
}
draws fire "▀"
draws life "▀"
draws matrix "ｱ"

# A saver from the person's directory, a broken one, and a command.
here
block=$(act screensaver_start name=pulse | jq -r .block_id)
until_screen "$block" pulse
expect_match "a saver from the directory draws, and knows the size" "$(screen "$block")" "pulse 80x24"
expect "on the terminal's own background, having asked for none" \
  "$(rex_ capture -s "$session" -b "$block" --format=html 2>/dev/null | grep -c background-color)" "0"
act screensaver_stop >/dev/null
until_count 0

here
block=$(act screensaver_start name=broken | jq -r .block_id)
until_screen "$block" boom
expect_match "a saver that fails shows why, and stays up to be read" "$(screen "$block")" "broken failed"
expect "stop closes the saver" "$(act screensaver_stop | jq -r .closed)" "1"
until_count 0

here
block=$(act screensaver_start name=clock | jq -r .block_id)
until_screen "$block" "20[0-9][0-9]"
expect_match "a command saver runs in the pane" "$(screen "$block")" "$(date +%Y)"
act screensaver_stop >/dev/null
until_count 0

here
out=$(act screensaver_start name=nope)
expect_match "an unknown saver is an error" "$out" 'There is no saver named "nope"'

# Idle: the watcher starts the saver.
away
until_count 1
expect "going idle starts a saver" "$(saver_count)" "1"
until_there 1
expect "and one on another host" "$(savers_there | grep -c .)" "1"
i=0
until on_host capture -s "$there" -b "$(savers_there)" 2>/dev/null | grep -q VIDEO || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect_match "which draws there, where the plugin isn't installed" \
  "$(on_host capture -s "$there" -b "$(savers_there)")" "VIDEO"
block=$(savers)
until_screen "$block" VIDEO
sleep 1

# The terminal reports the pointer. One that barely moves is a resting hand; one that
# travels is the person. The idle clock still says away, so only the saver itself can tell.
printf '\033[<35;10;10M\033[<35;11;10M' | rex_ send -s "$session" -b "$block" >/dev/null
sleep 1
expect "a nudge of the pointer leaves the saver up" "$(saver_count)" "1"
printf '\033[<35;30;15M' | rex_ send -s "$session" -b "$block" >/dev/null
until_count 0
expect "a moved pointer closes it" "$(saver_count)" "0"
until_there 0
expect "and the one on the other host" "$(savers_there | grep -c .)" "0"
sleep 5
expect "a saver that was closed doesn't come straight back" "$(saver_count)" "0"

# Once the person has been seen and has left again, it does, in every session. The watcher
# looks every five seconds while it waits for them.
here
second=$(rex_ new screensaver-test-2 --cwd "$base/home/work" --shell=none --json -- /bin/sleep 3600 | jq -r .session_id)
sleep 6
away
until_count 1
expect "it comes back after the person has been and gone" "$(saver_count)" "1"
i=0
while [ "$(saver_count_in "$second")" != "1" ] && [ $i -lt 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "going idle starts a saver in every session" "$(saver_count_in "$second")" "1"

# A key closes it too, with the idle clock still saying away, and the other session's saver
# goes with it.
block=$(savers)
until_screen "$block" VIDEO
sleep 1
rex_ send -s "$session" -b "$block" x >/dev/null
until_count 0
expect "a key closes an idle saver" "$(saver_count)" "0"
i=0
while [ "$(saver_count_in "$second")" != "0" ] && [ $i -lt 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "one saver waking closes the others" "$(saver_count_in "$second")" "0"

# Input anywhere else: the idle clock alone closes the saver.
here
sleep 6
away
until_count 1
sleep 3
here
until_count 0
expect "coming back closes it, with no key in the saver" "$(saver_count)" "0"
for _ in 1 2 3 4; do
  here
  sleep 1
done
expect "and it stays closed while the person is here" "$(saver_count)" "0"

# Touching the saver on the other host closes them all.
away
until_count 1
until_there 1
i=0
until on_host capture -s "$there" -b "$(savers_there)" 2>/dev/null | grep -q VIDEO || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
sleep 1
on_host send -s "$there" -b "$(savers_there)" x >/dev/null 2>&1
until_there 0
expect "a key closes the saver on the other host" "$(savers_there | grep -c .)" "0"
until_count 0
expect "and that closes the ones here" "$(saver_count)" "0"

# A host that can't be reached is noted, and doesn't keep the savers here from coming back.
on_host api call server.stop >/dev/null 2>&1
wait "$host_pid" 2>/dev/null
host_pid=
here
sleep 6
away
until_count 1
expect "savers start here without the other host" "$(saver_count)" "1"
here
until_count 0
expect_match "and the log says that it can't be reached" "$(cat "$state/watcher.log")" "$host: "

# A reload replaces the watcher rather than adding one.
rex_ config reload >/dev/null 2>&1
i=0
until [ "$(grep -c 'replaced by a newer watcher' "$state/watcher.log" 2>/dev/null)" = "1" ] || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "after a reload there is still one watcher" "$(watchers | grep -c .)" "1"

# A saver that was up before the reload is still the new watcher's to close.
here
away
until_count 1
rex_ config reload >/dev/null 2>&1
i=0
until [ "$(grep -c 'replaced by a newer watcher' "$state/watcher.log" 2>/dev/null)" = "2" ] || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
sleep 3
expect "a saver stays up through a reload" "$(saver_count)" "1"
here
until_count 0
expect "and the new watcher closes it" "$(saver_count)" "0"
here
away
until_count 1
# Longer than the margin in which input counts as the hand that started the saver.
sleep 3
expect "and it starts exactly one saver" "$(saver_count)" "1"
here
until_count 0

# A saver that someone runs in a pane of their own is left as it is: a command from the savers
# option, and a Lua saver under run.lua. No label marks either pane.
here
by_hand=$(rex_ new by-hand --cwd "$base/home/work" --shell=none --json -- \
  /bin/sh -c 'while :; do date; sleep 1; done' | jq -r .session_id)
lua_by_hand=$(rex_ new lua-by-hand --cwd "$base/home/work" --shell=none --json -- \
  "$(command -v "$rex_bin")" --autostart=false do "$root/lua/screensaver/run.lua" saver=dvd | jq -r .session_id)
sleep 6
away
until_count 1
expect "going idle starts a saver beside ones that run in panes of their own" "$(saver_count)" "1"
expect "but none over a saver's command" "$(saver_count_in "$by_hand")" "0"
expect "and none over a Lua saver" "$(saver_count_in "$lua_by_hand")" "0"
expect_match "and the log counts them" "$(grep 'idle: started' "$state/watcher.log" | tail -n 1)" \
  "left 2 where a saver runs already"
here
until_count 0
rex_ api call -s "$by_hand" session.destroy >/dev/null 2>&1
rex_ api call -s "$lua_by_hand" session.destroy >/dev/null 2>&1

# An app showing the session sizes a saver's pane at once, whoever started the saver.
size() {
  rex_ do -s "$session" -e "
    local size = rex.block.call('com.superlogical.terminal', 'size', { block_id = '$1' })
    print(size.columns .. 'x' .. size.rows)" 2>&1
}
until_size() {
  i=0
  until [ "$(size "$1")" = "$2" ] || [ $i -ge 25 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}
rex_ do "$root/tests/helpers/app.lua" --all columns=100 rows=30 > "$base/app.log" 2>&1 &
app_pid=$!
i=0
until grep -q listening "$base/app.log" || [ $i -ge 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
here
block=$(act screensaver_start name=pulse | jq -r .block_id)
until_size "$block" 100x30
expect "the app's size applies to a saver started by an action" "$(size "$block")" "100x30"
until_screen "$block" "pulse 100x30"
expect_match "and the saver draws at it" "$(screen "$block")" "pulse 100x30"
act screensaver_stop >/dev/null
until_count 0
here
sleep 6
away
until_count 1
block=$(savers)
until_size "$block" 100x30
expect "and to one started on idle" "$(size "$block")" "100x30"
kill "$app_pid" 2>/dev/null
wait "$app_pid" 2>/dev/null
act screensaver_stop >/dev/null
until_count 0

# With wake = "key", only a key closes a saver: not the pointer, a click, or the wheel, and not
# the idle clock either, which can't say here what kind of input it saw.
echo key > "$base/wake"
rex_ config reload >/dev/null 2>&1
i=0
until [ "$(grep -c 'replaced by a newer watcher' "$state/watcher.log" 2>/dev/null)" = "3" ] || [ $i -ge 175 ]; do
  sleep 0.2
  i=$((i + 1))
done
here
sleep 2
away
until_count 1
block=$(savers)
until_screen "$block" VIDEO
sleep 3
here
printf '\033[<35;10;10M\033[<35;30;15M\033[<0;30;15M\033[<0;30;15m\033[<64;30;15M' |
  rex_ send -s "$session" -b "$block" >/dev/null
sleep 4
expect "with wake = key, the mouse leaves the saver up" "$(savers)" "$block"
rex_ send -s "$session" -b "$block" x >/dev/null
until_count 0
expect "and a key closes it" "$(saver_count)" "0"

# With wake = "click", a key doesn't, except to close a saver that failed and says to press one.
echo click > "$base/wake"
rex_ config reload >/dev/null 2>&1
here
block=$(act screensaver_start | jq -r .block_id)
until_screen "$block" VIDEO
sleep 1
rex_ send -s "$session" -b "$block" x >/dev/null
sleep 1
expect "with wake = click, a key leaves the saver up" "$(savers)" "$block"
printf '\033[<0;30;15M' | rex_ send -s "$session" -b "$block" >/dev/null
until_count 0
expect "and a click closes it" "$(saver_count)" "0"
here
block=$(act screensaver_start name=broken | jq -r .block_id)
until_screen "$block" boom
sleep 1
rex_ send -s "$session" -b "$block" x >/dev/null
until_count 0
expect "a key still closes a saver that failed" "$(saver_count)" "0"

# The watcher doesn't outlive its server.
rex_ api call server.stop >/dev/null 2>&1
i=0
while [ -n "$(watchers)" ] && [ $i -lt 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "the watcher stops when the server does" "$(watchers | grep -c .)" "0"

if [ $failures -gt 0 ]; then
  echo "integration: $failures of $checks checks failed ($("$rex_bin" version 2>/dev/null | head -n 1))" >&2
  echo "the watcher's log:" >&2
  cat "$state/watcher.log" >&2
  exit 1
fi
echo "PASS integration: $checks checks ($("$rex_bin" version 2>/dev/null | head -n 1))" >&2

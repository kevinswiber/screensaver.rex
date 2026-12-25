#!/bin/sh
# Run the plugin for real, in a scratch Rex server: start savers, wake them, and let the
# watcher start and close them from a made-up idle clock.
#
#   tests/integration.sh
#
# See tests/helpers/scratch.sh for what it needs. tests/panes.sh does the same with savers over panes.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/helpers/scratch.sh"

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
reload
expect "after a reload there is still one watcher" "$(watchers | grep -c .)" "1"

# A saver that was up before the reload is still the new watcher's to close.
here
away
until_count 1
reload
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
reload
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

finish integration

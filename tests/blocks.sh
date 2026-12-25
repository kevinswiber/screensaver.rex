#!/bin/sh
# Run the plugin for real, in a scratch Rex server, with a saver that is a block of a Rex plugin's.
# Such a block closes itself, and knows nothing of the savers and panes around it.
#
#   tests/blocks.sh
#
# See tests/helpers/scratch.sh for what it needs. The block is in tests/block. Where Rex can't have
# plugins with blocks, this is skipped with a note.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
SCREENSAVER_TEST_BLOCK=1
export SCREENSAVER_TEST_BLOCK
. "$root/tests/helpers/scratch.sh"

skip() {
  echo "SKIP blocks: $1 ($("$rex_bin" version 2>/dev/null | head -n 1))" >&2
  exit 0
}

list=$(act screensaver_list)
expect_match "the savers can be listed" "$list" '"savers"'
[ -n "$(printf '%s' "$list" | jq -r '.savers[]? | select(.name == "block") | .name')" ] ||
  [ $failures -gt 0 ] || skip "this Rex has no rex.plugin"
types() {
  rex_ block types 2>/dev/null | grep -c '^test\.screensaver\.block '
}
i=0
until [ "$(types)" = "1" ] || [ $i -ge 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
! grep -q 'this Rex has no rex.block_type' "$base/server.log" || skip "this Rex has no rex.block_type"
expect "Rex has the block's type" "$(types)" "1"
expect "list says which block a saver is" \
  "$(printf '%s' "$list" | jq -c '.savers[] | select(.name == "block") | [.source, .block, .options]')" \
  '["option","test.screensaver.block",{"word":"awake"}]'

# Three panes, with the focus on the right. When a block that has the focus closes itself, Rex gives it
# to the last pane, or to the saver behind.
second=$(rex_ new screensaver-test-2 --cwd "$base/home/work" --shell=none --json -- /bin/sleep 3600 | jq -r .session_id)
right=$(rex_ split -s "$session" -b "$shell" --shell=none --json -- /bin/sleep 3600 | jq -r '.block_ids[0]')
rex_ split -s "$session" -b "$right" --split=below --focus=false --shell=none -- /bin/sleep 3600 >/dev/null

# The type, label, and owner of each floating block.
floating() {
  rex_ api call -s "$session" session.view |
    jq -r '.windows[].layers[] | select(.kind != "tiled") | .blocks[] | [.flavor, .label, .owner // "none"] | join(" ")'
}
nth() {
  savers | sed -n "$1p"
}
# touch_ BLOCK: press a key in a saver.
touch_() {
  rex_ send -s "$session" -b "$1" x >/dev/null 2>&1
}
until_focused() {
  i=0
  until [ "$(focused)" = "$1" ] || [ $i -ge 25 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}
# idle N: the person has been here, and leaves, which starts N savers.
idle() {
  here
  sleep 6
  away
  until_count "$1"
}

# reload_here: load the config again with the person here all along, so that no saver starts.
reload_here() {
  while here 2>/dev/null; do
    sleep 0.5
  done &
  hand=$!
  reload
  kill "$hand"
  wait "$hand" 2>/dev/null
  here
}

# By hand, over the window.
here
out=$(act screensaver_start name=block)
block=$(printf '%s' "$out" | jq -r .block_id)
expect "start reports the saver" "$(printf '%s' "$out" | jq -r .saver)" "block"
expect "which is one floating block of its type, with a saver's label, given up" \
  "$(floating)" "test.screensaver.block Screensaver none"
expect "and has the focus" "$(focused)" "$block"
# It draws once it has a size, which an app would give it.
rex_ block call -s "$session" -b "$block" resize '{"columns": 60, "rows": 10}' >/dev/null 2>&1
until_screen "$block" "block awake"
expect_match "the block has the saver's options" "$(screen "$block")" "block awake"
expect "stop closes it" "$(act screensaver_stop | jq -r .closed)" "1"
until_count 0

expect_match "a type that the server doesn't have is an error that names it, and the saver" \
  "$(act screensaver_start name=missing)" \
  'the "missing" saver is a test.screensaver.missing block, and this server has no such block type'
out=$(act screensaver_start name=refused)
expect_match "options that the block refuses are too" "$out" 'the "refused" saver: '
expect_match "with what is wrong with them" "$out" "sound"
expect "neither leaves anything open" "$(floating)" ""

# On idle, over the window of each session. The other host has no such block.
echo block > "$base/saver"
reload_here
idle 1
i=0
while [ "$(saver_count_in "$second")" != "1" ] && [ $i -lt 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "going idle starts the block in every session" \
  "$(floating) $(saver_count_in "$second")" "test.screensaver.block Screensaver none 1"
until_there 1
i=0
until on_host capture -s "$there" -b "$(savers_there)" 2>/dev/null | grep -q VIDEO || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect_match "and a Lua saver on another host" "$(on_host capture -s "$there" -b "$(savers_there)")" "VIDEO"
touch_ "$(savers)"
until_count 0
i=0
while [ "$(saver_count_in "$second")" != "0" ] && [ $i -lt 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
until_there 0
expect "a block that closes itself takes the others with it" \
  "$(saver_count) $(saver_count_in "$second") $(savers_there | grep -c .)" "0 0 0"
until_focused "$right"
expect "and the focus goes back to the pane it was in" "$(focused)" "$right"

idle 1
sleep 3
here
until_count 0
expect "coming back closes a block too, with the focus where it was" "$(saver_count) $(focused)" "0 $right"

# In each session on its own. A script can move the focus to a pane under it, or a new pane can take it.
echo false > "$base/wake_all"
reload_here
idle 1
expect "a block over the window has the focus" "$(focused)" "$(savers)"
rex_ focus -s "$session" "$shell" >/dev/null
sleep 1
expect "which can go to a pane under it" "$(saver_count) $(focused)" "1 $shell"
touch_ "$(savers)"
until_count 0
sleep 1
expect "and stays there when the block closes itself" "$(saver_count) $(focused)" "0 $shell"
# The one in the other session is still up.
act screensaver_stop >/dev/null
rex_ focus -s "$session" "$right" >/dev/null
rm "$base/wake_all"

# Over each pane.
echo panes > "$base/cover"
reload_here
idle 3
expect "there is a block over each pane" "$(floating | grep -c '^test.screensaver.block Screensaver none$')" "3"
touch_ "$(nth 3)"
until_count 0
until_focused "$right"
expect "touching one closes them all, and the focus goes back" "$(saver_count) $(focused)" "0 $right"
here
act screensaver_start name=block >/dev/null
touch_ "$(nth 2)"
until_count 0
until_focused "$right"
expect "and so when they were started by hand" "$(saver_count) $(focused)" "0 $right"

# Each on its own.
echo false > "$base/wake_all"
reload_here
idle 3
expect "the one over the pane with the focus has it" "$(focused)" "$(nth 2)"
touch_ "$(nth 2)"
until_count 2
until_focused "$right"
expect "a block that wakes apart gives the pane under it the focus" "$(saver_count) $(focused)" "2 $right"
touch_ "$(nth 2)"
until_count 1
sleep 1
expect "but not when the focus was elsewhere" "$(saver_count) $(focused)" "1 $right"
act screensaver_stop >/dev/null
until_count 0
here
act screensaver_start name=block >/dev/null
# The watcher hears of these as they open.
sleep 1
here
touch_ "$(nth 2)"
until_count 2
until_focused "$right"
expect "and so when they were started by hand, one at a time" "$(saver_count) $(focused)" "2 $right"
act screensaver_stop >/dev/null
until_count 0

# The watcher sees to all of that. Without it, a block closes alone.
rm "$base/wake_all"
reload_here
for pid in $(watchers); do
  kill "$pid"
done
act screensaver_start name=block >/dev/null
touch_ "$(nth 2)"
until_count 2
sleep 1
expect "with no watcher, a block that closes itself leaves the others up" "$(saver_count)" "2"
expect "and stop closes those" "$(act screensaver_stop | jq -r .closed)" "2"

finish blocks

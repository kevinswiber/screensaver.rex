#!/bin/sh
# Run the plugin for real, in a scratch Rex server, with a saver over each pane: savers that wake
# together, and savers that wake on their own.
#
#   tests/panes.sh
#
# See tests/helpers/scratch.sh for what it needs.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/helpers/scratch.sh"

second=$(rex_ new screensaver-test-2 --cwd "$base/home/work" --shell=none --json -- /bin/sleep 3600 | jq -r .session_id)

# With cover = "panes", each pane gets a saver of its own.
here
right=$(rex_ split -s "$session" -b "$shell" --shell=none --json -- /bin/sleep 3600 | jq -r '.block_ids[0]')
rex_ split -s "$session" -b "$right" --split=below --focus=false --shell=none -- /bin/sleep 3600 >/dev/null
on_host split -s "$there" --shell=none -- /bin/sleep 3600 >/dev/null
expect "the session has three panes, with the focus on the right" "$(focused)" "$right"
block=$(act screensaver_start | jq -r .block_id)
until_screen "$block" VIDEO
sleep 1
rex_ send -s "$session" -b "$block" x >/dev/null 2>&1
until_count 0
expect "one saver over them all gives the focus back to the right one" "$(focused)" "$right"
printf '%s\n' 'local n = math.random(1e9)' \
  'return { frame = function(screen) screen:put(2, 2, "dice " .. n) end }' > "$base/savers/dice.lua"
echo panes > "$base/cover"
reload
here
out=$(act screensaver_start name=dice)
block=$(printf '%s' "$out" | jq -r .block_id)
expect "start opens a saver over each pane" "$(printf '%s' "$out" | jq -r '.panes[].block_id')" "$(savers)"
expect "each where its pane is" "$(
  rex_ api call -s "$session" session.view | jq -c '[.windows[].layers[] | select(.kind != "tiled") | .bounds]'
)" "[[0,0,0.5,1],[0.5,0,0.5,0.5],[0.5,0.5,0.5,0.5]]"
expect "the one over the pane with the focus has it" "$(focused)" "$(savers | sed -n 2p)"
rolls=
for each in $(savers); do
  until_screen "$each" "dice [0-9]"
  rolls="$rolls$(screen "$each" | grep -o 'dice [0-9]*')
"
done
expect "savers that start together don't play alike" "$(printf '%s' "$rolls" | sort -u | grep -c .)" "3"
expect "a second start opens no more" "$(act screensaver_start | jq -r .already) $(saver_count)" "true 3"
sleep 1
rex_ send -s "$session" -b "$block" x >/dev/null 2>&1
until_count 0
expect "a key closes them all" "$(saver_count)" "0"
expect "and the focus goes back to the pane it was in" "$(focused)" "$right"

# They wake together with no watcher to close them, as with watch = false or on another host.
for pid in $(watchers); do
  kill "$pid"
done
here
act screensaver_start name=dice >/dev/null
for each in $(savers); do
  until_screen "$each" "dice [0-9]"
done
sleep 1
expect "there are three savers and no watcher" "$(saver_count) $(watchers | grep -c .)" "3 0"
rex_ send -s "$session" -b "$(savers | sed -n 3p)" x >/dev/null 2>&1
until_count 0
expect "touching any one closes the rest, without the watcher" "$(saver_count)" "0"
expect "and the focus goes back then too" "$(focused)" "$right"
rex_ config reload >/dev/null 2>&1
i=0
until [ -n "$(watchers)" ] || [ $i -ge 50 ]; do
  sleep 0.2
  i=$((i + 1))
done

# On idle, here and on the other host.
here
sleep 2
away
until_count 3
expect "going idle starts a saver over each pane" "$(saver_count)" "3"
until_there 2
expect "and over each on another host" "$(savers_there | grep -c .)" "2"
i=0
while [ "$(saver_count_in "$second")" != "1" ] && [ $i -lt 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "and one in a session with one pane" "$(saver_count_in "$second")" "1"
expect_match "the log counts them" "$(cat "$state/watcher.log")" "idle: started 4 saver(s) in 2 session(s)"
sleep 3
here
until_count 0
until_there 0
expect "coming back closes every one" \
  "$(saver_count) $(saver_count_in "$second") $(savers_there | grep -c .)" "0 0 0"
expect "with the focus where it was" "$(focused)" "$right"

# A zoomed pane fills the window, so it gets the only saver.
rex_ api call -s "$session" session.zoom_block "{\"block_id\": \"$right\", \"zoom\": true}" >/dev/null
here
act screensaver_start name=dice >/dev/null
expect "a zoomed pane gets the only saver" "$(saver_count)" "1"
act screensaver_stop >/dev/null
until_count 0
rex_ api call -s "$session" session.zoom_block "{\"block_id\": \"$right\", \"zoom\": false}" >/dev/null

# A program that ends takes the others with it, though it knows nothing of them.
here
block=$(act screensaver_start name=clock | jq -r .block_id)
until_screen "$block" "20[0-9][0-9]"
expect "a program goes over each pane" "$(saver_count)" "3"
printf '\003' | rex_ send -s "$session" -b "$block" >/dev/null
until_count 0
expect "and one that ends closes the rest" "$(saver_count) $(focused)" "0 $right"

# With wake_all = false, each saver stays up until it is touched itself.
nth() {
  savers | sed -n "$1p"
}
places() {
  rex_ api call -s "$session" session.view |
    jq -c '[.windows[].layers[] | select(.blocks[]?.label == "Screensaver") | .bounds] | sort'
}
# touch_there BLOCK: press a key in a saver on the other host, once it reads the keyboard.
touch_there() {
  i=0
  until on_host capture -s "$there" -b "$1" 2>&1 | grep -q VIDEO || [ $i -ge 50 ]; do
    sleep 0.2
    i=$((i + 1))
  done
  sleep 1
  on_host send -s "$there" -b "$1" x >/dev/null
}
echo false > "$base/wake_all"
reload
here
sleep 2
away
until_count 3
until_there 2
expect "going idle covers every pane" "$(saver_count) $(savers_there | grep -c .)" "3 2"
over_left=$(nth 1) over_right=$(nth 2) over_low=$(nth 3)
for each in "$over_left" "$over_right" "$over_low"; do
  until_screen "$each" VIDEO
done
sleep 1
rex_ send -s "$session" -b "$over_low" x >/dev/null
until_count 2
expect "a touched saver closes, and no other" "$(savers | tr '\n' ' ')" "$over_left $over_right "
expect "which leaves the focus in the one that has it" "$(focused)" "$over_right"
printf '\033[<0;3;3M' | rex_ send -s "$session" -b "$over_left" >/dev/null
until_count 1
expect "a click gives the focus to the pane under the saver" "$(savers) $(focused)" "$over_right $shell"
expect "the other host's savers stay up too" "$(savers_there | grep -c .)" "2"
touch_there "$(savers_there | head -n 1)"
until_there 1
expect "until they are touched" "$(savers_there | grep -c .) $(saver_count)" "1 1"
# The watcher looks every five seconds while it waits for the person.
for _ in 1 2 3 4 5 6; do
  here
  sleep 1
done
expect "being back closes none of them" "$(savers)" "$over_right"
away
until_count 3
until_there 2
expect "idle again, the bare panes are covered" "$(saver_count) $(savers_there | grep -c .)" "3 2"
expect "and the one that was up is still the same" "$(savers | grep -c "$over_right")" "1"
for each in $(savers_there); do
  touch_there "$each"
done
until_there 0
expect "and there too, each closes when it is touched" "$(savers_there | grep -c .)" "0"

# People work beside these, so they keep to their panes.
here
low=$(rex_ api call -s "$session" session.view | jq -r '.windows[].layers[0].blocks[2].block_id')
rex_ api call -s "$session" block.close "{\"block_id\": \"$low\"}" >/dev/null
until_count 2
i=0
until [ "$(places)" = "[[0,0,0.5,1],[0.5,0,0.5,1]]" ] || [ $i -ge 25 ]; do
  sleep 0.2
  i=$((i + 1))
done
expect "a pane that closes takes its saver, and the one beside it grows" "$(places)" "[[0,0,0.5,1],[0.5,0,0.5,1]]"

# Dragging a saver's edge reaches Rex as a change to its layer. The pane under it follows, so the
# border moves, and then so does the saver on the other side of it.
tiles() {
  rex_ api call -s "$session" session.view |
    jq -c '[.windows[].layers[0].layout | .. | objects | select(.block_id) | .rect | map(. * 1000 | round)]'
}
until_tiles() {
  i=0
  until [ "$(tiles)" = "$1" ] || [ $i -ge 25 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}
drag() {
  rex_ api call -s "$session" session.resize_layer "{\"layer_id\": \"$1\", \"bounds\": $2}" >/dev/null
}
focus_before=$(focused)
layer_right=$(rex_ api call -s "$session" session.view | jq -r '
  .windows[].layers[] | select(.blocks[]?.label == "Screensaver" and .bounds[0] == 0.5) | .layer_id')
here
for bounds in "[0.45, 0, 0.55, 1]" "[0.4, 0, 0.6, 1]" "[0.3, 0, 0.7, 1]" "[0.25, 0, 0.75, 1]"; do
  drag "$layer_right" "$bounds"
done
until_tiles "[[0,0,250,1000],[250,0,750,1000]]"
expect "dragging a saver's edge moves the pane's border" "$(tiles)" "[[0,0,250,1000],[250,0,750,1000]]"
sleep 1
expect "and the savers stay over their panes" "$(places)" "[[0,0,0.25,1],[0.25,0,0.75,1]]"
drag "$layer_right" "[0.1, 0, 0.75, 1]"
sleep 2
expect "one that is dragged by its header goes back" "$(places) $(tiles)" \
  "[[0,0,0.25,1],[0.25,0,0.75,1]] [[0,0,250,1000],[250,0,750,1000]]"
expect "with the focus where it was" "$(focused)" "$focus_before"
drag "$layer_right" "[0.5, 0, 0.5, 1]"
until_tiles "[[0,0,500,1000],[500,0,500,1000]]"
expect "and the edge can be dragged back" "$(tiles)" "[[0,0,500,1000],[500,0,500,1000]]"
act screensaver_stop >/dev/null
until_count 0
here
act screensaver_start name=clock >/dev/null
for each in $(savers); do
  until_screen "$each" "20[0-9][0-9]"
done
printf '\003' | rex_ send -s "$session" -b "$(focused)" >/dev/null
until_count 1
sleep 1
expect "a program that ends closes alone, and gives its pane the focus" "$(saver_count) $(focused | cut -c1-6)" "1 block:"
expect "which is no saver" "$(savers | grep -c "$(focused)")" "0"
act screensaver_stop >/dev/null
until_count 0

# Rex ends a floating pane's zoom when a saver takes the focus, so what the zoom hid is covered too.
cat > "$base/float.lua" <<'LUA'
local view = rex.session.view()
local made = assert(rex.call("session.new_layer", {
  session_id = view.session_id,
  window_id = view.active_window_id,
  bounds = { 0.25, 0.25, 0.5, 0.5 },
  focus = true,
  layout = rex.layout.block({
    flavor = "com.superlogical.terminal.shell",
    options = { shell = "none", command = { "/bin/sleep", "3600" } },
  }),
}))
print(made.block_ids[1])
LUA
here
float=$(rex_ do -s "$session" "$base/float.lua" 2>/dev/null | grep -o 'block:[0-9a-f-]*' | head -n 1)
rex_ api call -s "$session" session.zoom_block "{\"block_id\": \"$float\", \"zoom\": true}" >/dev/null
expect "a floating pane is zoomed" \
  "$(rex_ api call -s "$session" session.view | jq -r '.windows[].zoomed_block_id')" "$float"
sleep 2
away
until_count 3
sleep 2
expect "its saver goes where it is without the zoom, and the rest get theirs" \
  "$(places)" "[[0,0,0.5,1],[0.25,0.25,0.5,0.5],[0.5,0,0.5,1]]"
over_float=$(focused)
# The window's layers from back to front, without the tiles: f for the floating pane, l and r for the
# savers over the tiles, and s for the one over the floating pane.
stack() {
  rex_ api call -s "$session" session.view | jq -r --arg float "$float" '
    [.windows[].layers[1:][] | if .blocks[0].block_id == $float then "f"
      else {"0": "l", "0.5": "r", "0.25": "s"}[.bounds[0] | tostring] end] | join("")'
}
expect "each saver is right in front of its pane" "$(stack)" "lrfs"
until_screen "$over_float" VIDEO
sleep 1
rex_ send -s "$session" -b "$over_float" x >/dev/null
until_count 2
expect "and gives it back the focus, in front of the savers over the tiles" \
  "$(saver_count) $(focused) $(stack)" "2 $float lrf"
here
act screensaver_start name=pulse >/dev/null
until_count 3
over_left=$(rex_ api call -s "$session" session.view | jq -r '
  .windows[].layers[] | select(.blocks[]?.label == "Screensaver" and .bounds[0] == 0) | .blocks[0].block_id')
until_screen "$over_left" VIDEO
sleep 1
rex_ send -s "$session" -b "$over_left" x >/dev/null
until_count 2
act screensaver_start name=pulse >/dev/null
until_count 3
expect "a tile's saver that opens later doesn't go over the floating pane's" "$(stack)" "lrfs"

finish panes

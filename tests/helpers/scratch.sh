# shellcheck shell=sh
# A scratch Rex server for the integration tests to source, and what they do with it. Set `root` to
# the checkout first.
#
# Starts a Rex server of its own (temp socket, state, HOME, and XDG dirs) with tests/config.lua
# as its config, which loads this checkout, and a second one that stands in for another host. It
# never talks to your own Rex server, and no Rex app is attached, so nothing appears on your screen.
# Needs `rex` and `jq` on PATH; set SCREENSAVER_TEST_REX to pick another rex binary. Each test that
# sources this has servers and files of its own, so they can run at the same time.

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
  SCREENSAVER_TEST_COVER_FILE="$base/cover" SCREENSAVER_TEST_WAKE_ALL_FILE="$base/wake_all" \
  SCREENSAVER_TEST_SAVER_FILE="$base/saver" SCREENSAVER_TEST_HOST="$host" \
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

# reload: load the config again, and wait up to 35 seconds for the watcher before to make way.
replaced() {
  grep -c 'replaced by a newer watcher' "$state/watcher.log" 2>/dev/null
}
reload() {
  before=$(replaced)
  rex_ config reload >/dev/null 2>&1
  i=0
  until [ "$(replaced)" != "$before" ] || [ $i -ge 175 ]; do
    sleep 0.2
    i=$((i + 1))
  done
}

# finish NAME: say how the checks went, and exit.
finish() {
  if [ $failures -gt 0 ]; then
    echo "$1: $failures of $checks checks failed ($("$rex_bin" version 2>/dev/null | head -n 1))" >&2
    echo "the watcher's log:" >&2
    cat "$state/watcher.log" >&2
    exit 1
  fi
  echo "PASS $1: $checks checks ($("$rex_bin" version 2>/dev/null | head -n 1))" >&2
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

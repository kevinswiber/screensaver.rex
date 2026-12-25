#!/bin/sh
# Run the tests.
#
#   tests/run.sh              # every runtime: luajit, lua, and rex
#   tests/run.sh luajit       # one runtime, or several: tests/run.sh luajit rex
#
# luajit and lua run the specs in tests/*_spec.lua. rex runs the same specs in Rex's own Lua
# with `rex config check`, which loads a file without a server, and then tests/integration.sh,
# tests/panes.sh, and tests/blocks.sh, which run the actions in scratch Rex servers. Naming a runtime
# that isn't installed is an error; with no arguments, a missing one is skipped with a note.

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
failed=0

run_specs() {
  for spec in tests/*_spec.lua; do
    "$@" "$spec" || failed=1
  done
}

# `rex config check` prints a report of the config after the file's own output. Show it only
# when the file failed.
rex_check() {
  if ! output=$(rex --autostart=false config check "$1" 2>&1); then
    printf '%s\n' "$output" >&2
    return 1
  fi
  printf '%s\n' "$output" | grep '^PASS ' >&2
}

run_runtime() {
  case "$1" in
    luajit | lua)
      run_specs "$1"
      ;;
    rex)
      run_specs rex_check
      # Each has a server of its own, so they needn't wait for each other.
      tests/panes.sh &
      panes=$!
      tests/blocks.sh &
      blocks=$!
      tests/integration.sh || failed=1
      wait "$panes" || failed=1
      wait "$blocks" || failed=1
      ;;
    *)
      echo "run: unknown runtime $1 (use luajit, lua, or rex)" >&2
      exit 2
      ;;
  esac
}

if [ $# -eq 0 ]; then
  for runtime in luajit lua rex; do
    if command -v "$runtime" >/dev/null 2>&1; then
      run_runtime "$runtime"
    else
      echo "SKIP $runtime: not on PATH" >&2
    fi
  done
else
  for runtime in "$@"; do
    if ! command -v "$runtime" >/dev/null 2>&1; then
      echo "run: $runtime is not on PATH" >&2
      exit 1
    fi
    run_runtime "$runtime"
  done
fi

exit $failed

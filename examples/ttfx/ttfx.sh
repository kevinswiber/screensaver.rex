#!/bin/sh
# Omarchy's screensaver in a Rex pane: ttfx (https://github.com/omacom/ttfx) plays its effects
# over the text in ttfx.txt, one after another in random order, until a key is pressed.
#
#   ttfx.sh [TEXT_FILE]
#
# Set TTFX_EFFECTS to a list, such as "matrix beams", to pick from only those.

text=${1:-$(dirname "$0")/ttfx.txt}
hold=3 # Seconds the finished text stays up between effects.
PATH=$PATH:$HOME/.cargo/bin

# Plays effects until it is told to stop, or one fails.
play() {
  child=
  trap 'kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; exit 0' TERM HUP INT
  while :; do
    printf '\033[0m\033[2J\033[H'
    # shellcheck disable=SC2086 # The effects are separate arguments.
    ttfx --input-file "$text" --canvas-width 0 --canvas-height 0 --anchor-canvas c --anchor-text c \
      --no-eol --no-restore-cursor --random-effect ${TTFX_EFFECTS:+--include-effects $TTFX_EFFECTS} &
    child=$!
    wait "$child" || break
    sleep "$hold" &
    child=$!
    wait "$child"
  done
  printf '\r\n\r\n  ttfx stopped. Press any key to close.'
}

tty_mode=$(stty -g) || exit 1
player=
finish() {
  trap '' TERM HUP INT
  kill "$player" 2>/dev/null
  wait "$player" 2>/dev/null
  # The theme's background, the cursor, and the main screen again.
  printf '\033]111\033\\\033[0m\033[?25h\033[?1049l'
  stty "$tty_mode" 2>/dev/null
  exit 0
}
trap finish TERM HUP INT

# One key at a time, not echoed. Output keeps its line endings, which ttfx relies on.
stty -icanon -echo min 1 time 0
# The alternate screen, no cursor, and a black pane: the effects are made for a dark background.
printf '\033[?1049h\033[?25l\033]11;#000000\033\\'
play &
player=$!
dd bs=1 count=1 < /dev/tty > /dev/null 2>&1
finish

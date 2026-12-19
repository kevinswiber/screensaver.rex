#!/bin/sh
# An idle clock for tests: prints the seconds since FILE was last modified. Touching the file
# is the person coming back, and an old date on it is the person long gone.
#
#   tests/helpers/idle.sh FILE

now=$(date +%s)
# GNU stat first: its -f means something else, and prints.
modified=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1") || exit 1
echo $((now - modified))

#!/bin/zsh
# Two Flicks side by side. Shows the pill for about twenty seconds, and presses nothing.
#   test/pair-test.sh
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
offline=1 app_test pair test/PairTest.swift "$work/Pair" 2> >(grep -v 'was built for newer' >&2)
status_=0
"$work/Pair" "$@" || status_=$?
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"
exit $status_

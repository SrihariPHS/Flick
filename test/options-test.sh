#!/bin/zsh
# The cards to pick from. Needs no screen, mouse, microphone or model.
#   test/options-test.sh [DIR]    with DIR, also pictures in both themes
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
offline=1 app_test options test/OptionsTest.swift "$work/Options" 2> >(grep -v 'was built for newer' >&2)
status_=0
"$work/Options" "$@" || status_=$?
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"
exit $status_

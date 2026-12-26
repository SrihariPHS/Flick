#!/bin/zsh
# The guide's card and outline, on made-up screens and one small window of its own. About 15 seconds after building.
#   test/coach-test.sh [folder for a picture]
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
target=(-swift-version 5 -target arm64-apple-macos26.0)
swiftc $target test/FollowFixture.swift -o "$work/Fixture" &
offline=1 app_test coach test/CoachTest.swift "$work/CoachTest" 2> >(grep -E 'error|Coach.swift' >&2)
wait
if [[ -n ${COACH_KEEP:-} ]]; then cp "$work/CoachTest" "$work/Fixture" "$COACH_KEEP/"; fi
code=0;"$work/CoachTest" "$work/Fixture" $@ || code=$?
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"; exit $code

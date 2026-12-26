#!/bin/zsh
# What Flick keeps when it watches someone work. Needs no screen, unless asked for `real`: then it opens a small app
# of its own and uses the real pointer and keyboard on it for about ten seconds.
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
target=(-swift-version 5 -target arm64-apple-macos26.0)
swiftc $target test/WatchFixture.swift -o "$work/Fixture" &
offline=1 app_test watch test/WatchTest.swift "$work/WatchTest" 2> >(grep -E 'error|Watch.swift' >&2)
wait
code=0;"$work/WatchTest" ${1:+"$work/Fixture"} || code=$?
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"; exit $code

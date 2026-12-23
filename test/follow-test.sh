#!/bin/zsh
# Notes that stay with what they are about. Shows a small window of its own for about 25 seconds and never moves the pointer.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d)
swiftc -swift-version 5 -target arm64-apple-macos26.0 test/FollowFixture.swift -o "$work/Fixture" &
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Follow.swift test/FollowTest.swift -o "$work/Follow"
wait
status_=0
"$work/Follow" "$work/Fixture" || status_=$?
rm -rf "$work"
exit $status_

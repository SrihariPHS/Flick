#!/bin/zsh
# Exercise the real agent's first read and proof checks without a model, an app or anyone's files.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home/Downloads"
# Replace only the command-line entry point, as app.sh does for the app tests.
sed '/^let given = CommandLine.arguments/,$d' agent/main.swift > "$work/main.swift"
cat test/FirstReadTest.swift >> "$work/main.swift"
setopt extendedglob
swiftc -swift-version 5 agent/*.swift~agent/main.swift "$work/main.swift" -o "$work/check"
CFFIXED_USER_HOME="$work/home" FLICK_DATA="$work/data" "$work/check" "$work"

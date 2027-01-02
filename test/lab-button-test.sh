#!/bin/zsh
# Use the actual snapshot comparison without starting the engine or touching any windows.
set -eu
setopt extendedglob
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -whole-module-optimization -parse-as-library \
    engine/cu3/*.swift~engine/cu3/main.swift test/LabButtonTest.swift -o "$work/check"
"$work/check"

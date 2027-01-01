#!/bin/zsh
# Use the engine's step parser and assertion loop without starting the daemon or reading a desktop.
set -eu
setopt extendedglob
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Give the test extension the read method. If the substitution stops matching, the duplicate method fails to compile.
sed 's/^    private func read(/    private func liveRead(/' engine/cu3/Act.swift > "$work/Act.swift"
cat test/LabCheckboxTest.swift >> "$work/Act.swift"
swiftc -swift-version 5 -whole-module-optimization -parse-as-library \
    engine/cu3/*.swift~engine/cu3/(main|Act).swift "$work/Act.swift" -o "$work/check"
"$work/check"

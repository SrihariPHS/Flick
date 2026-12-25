#!/bin/zsh
# Builds TerpPilot's Mac engine for the exam:  test/exam/rival/build.sh FOLDER   ->  prints the program's path. Needs macOS 26.
set -euo pipefail
here="${0:A:h}"; to="${1:A}"; version="${TERP_VERSION:-311d6c7}"
[[ -d "$to/.git" ]] || git clone -q https://github.com/OnlyTerp/TerpPilot "$to"
cd "$to"; git checkout -q "$version" -- mac; cd mac
mkdir -p Sources/exam-rival; cp "$here/main.swift" Sources/exam-rival/
grep -q exam-rival Package.swift || perl -0pi -e 's/(        \.testTarget)/        .executableTarget(name: "exam-rival", dependencies: ["TerpCore"], swiftSettings: [.swiftLanguageMode(.v5)]),\n$1/' Package.swift
swift build -c release --product exam-rival >&2
echo "$(swift build -c release --show-bin-path)/exam-rival"

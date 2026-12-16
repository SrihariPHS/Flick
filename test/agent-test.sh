#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
sed '/^@main struct FlickApp/,$d;s/UserDefaults.standard/UserDefaults(suiteName:"FlickTest")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
swiftc -swift-version 5 -target arm64-apple-macos26.0 "$work/Copy.swift" "$work/Recall.swift" test/AgentTest.swift Voice.swift Activity.swift Context.swift Companion.swift Quick.swift Ink.swift Parakeet.swift "${flags[@]}" -o "$work/AgentTest"
cp bridge.py outcomes.py ink.py "$work/"
"$work/AgentTest" "$@"

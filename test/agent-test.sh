#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
echo "Test executable: $work/AgentTest"
sed '/^@main struct FlickApp/,$d;s/UserDefaults.standard/UserDefaults(suiteName:"FlickTest-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
swiftc -j 3 -swift-version 5 -target arm64-apple-macos26.0 "$work/Copy.swift" "$work/Recall.swift" test/AgentTest.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Assist.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/AgentTest"
swiftc Foreground.swift -o "$work/Foreground"
cp *.py "$work/"
"$work/AgentTest" "$@"

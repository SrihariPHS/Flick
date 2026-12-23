#!/bin/zsh
# What Flick keeps when it watches someone work. Needs no screen, unless asked for `real`: then it opens a small app
# of its own and uses the real pointer and keyboard on it for about ten seconds.
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickWatch-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
target=(-swift-version 5 -target arm64-apple-macos26.0)
swiftc $target test/WatchFixture.swift -o "$work/Fixture" &
swiftc -j 3 $target "$work/Copy.swift" "$work/Recall.swift" test/WatchTest.swift Assist.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/WatchTest" 2> >(grep -E 'error|Watch.swift' >&2)
wait
code=0;"$work/WatchTest" ${1:+"$work/Fixture"} || code=$?
defaults delete "FlickWatch-$$" 2>/dev/null || true
rm -rf "$work"; exit $code

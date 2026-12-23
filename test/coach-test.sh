#!/bin/zsh
# The guide's card and outline, on made-up screens and one small window of its own. About 15 seconds after building.
#   test/coach-test.sh [folder for a picture]
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickCoach-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
target=(-swift-version 5 -target arm64-apple-macos26.0)
swiftc $target test/FollowFixture.swift -o "$work/Fixture" &
swiftc -j 3 $target "$work/Copy.swift" "$work/Recall.swift" test/CoachTest.swift Assist.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/CoachTest" 2> >(grep -E 'error|Coach.swift' >&2)
wait
if [[ -n ${COACH_KEEP:-} ]]; then cp "$work/CoachTest" "$work/Fixture" "$COACH_KEEP/"; fi
code=0;"$work/CoachTest" "$work/Fixture" $@ || code=$?
defaults delete "FlickCoach-$$" 2>/dev/null || true
rm -rf "$work"; exit $code

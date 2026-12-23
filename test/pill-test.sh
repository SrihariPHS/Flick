#!/bin/zsh
# Drives the pill with real clicks and keys. It moves the pointer for about two minutes.
#   test/pill-test.sh            behaviour
#   test/pill-test.sh shots DIR  pictures of every state in both themes
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
# No model, no microphone: the test sets what Flick is doing.
sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickPill-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
swiftc -swift-version 5 test/KeySink.swift -o "$work/KeySink"
swiftc -j 3 -swift-version 5 -target arm64-apple-macos26.0 "$work/Copy.swift" "$work/Recall.swift" test/PillTest.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Assist.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/PillTest" 2> >(grep -v 'was built for newer' >&2)
status_=0
if [[ ${1:-} == shots ]]; then
  export PILL_SHOTS=${2:?folder}; mkdir -p "$PILL_SHOTS"
  "$work/PillTest" "$work/KeySink" --shots; "$work/PillTest" "$work/KeySink" --shots dark
else
  "$work/PillTest" "$work/KeySink" || status_=$?
fi
defaults delete "FlickPill-$$" 2>/dev/null || true
rm -rf "$work"
exit $status_

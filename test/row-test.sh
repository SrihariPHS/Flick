#!/bin/zsh
# Several Flicks in a row: adding, switching, closing. Needs no screen, mouse or microphone.
#   test/row-test.sh [DIR]    with DIR, also pictures of each movement in both themes
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickRow-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
# No microphone either: asking for one is where a call would begin to listen.
sed 's/AVCaptureDevice.requestAccess(for:.audio){ok in/({(done:@escaping(Bool)->Void) in}){ok in/' Voice.swift > "$work/Voice.swift"
swiftc -j 3 -swift-version 5 -target arm64-apple-macos26.0 "$work/Copy.swift" "$work/Recall.swift" "$work/Voice.swift" test/RowPreview.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Assist.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/Row" 2> >(grep -v 'was built for newer' >&2)
status_=0
"$work/Row" "$@" || status_=$?
if [[ -n ${1:-} ]]; then "$work/Row" "$1" dark || status_=$?; fi
defaults delete "FlickRow-$$" 2>/dev/null || true
rm -rf "$work"
exit $status_

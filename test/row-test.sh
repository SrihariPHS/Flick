#!/bin/zsh
# Several Flicks in a row: adding, switching, closing. Needs no screen, mouse or microphone.
#   test/row-test.sh [DIR]    with DIR, also pictures of each movement in both themes
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
# No microphone either: asking for one is where a call would begin to listen.
sed 's/AVCaptureDevice.requestAccess(for:.audio){ok in/({(done:@escaping(Bool)->Void) in}){ok in/' Voice.swift > "$work/Voice.swift"
swiftc -j 3 -swift-version 5 -target arm64-apple-macos27.2 "$work/Copy.swift" "$work/Recall.swift" "$work/Voice.swift" test/RowPreview.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Follow.swift Settings.swift Servers.swift Context.swift Calls.swift Welcome.swift Companion.swift Quick.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/Row" 2> >(grep -v 'was built for newer' >&2)
status_=0
if [[ -n ${1:-} ]]; then mkdir -p "$1"; fi
"$work/Row" "$@" || status_=$?
# Added, closed and switched at any moment, at each edge of the screen: nothing may touch the window's own edge.
# Also on a Mac that is held up in the middle of a movement. Side by side, each with things of its own.
suite=$FLICK_TEST_SUITE;names=();pids=()
for each in "1" "2 3" "1 slow" "4 slow" "5 slow"; do
  name=${each// /-};mkdir -p "$work/$name"
  FLICK_TEST_WORK="$work/$name" FLICK_TEST_SUITE="$suite-$name" "$work/Row" stress ${=each} >"$work/$name.txt" 2>&1 &
  names+=($name);pids+=($!)
done
for i in {1..$#names}; do
  name=$names[i];wait $pids[i] || status_=$?
  echo "stress $name";cat "$work/$name.txt";defaults delete "$suite-$name" 2>/dev/null || true
done
if [[ -n ${1:-} ]]; then "$work/Row" "$1" dark || status_=$?; fi
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"
exit $status_

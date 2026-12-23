#!/bin/zsh
# The guide end to end on a real app, with the real model. Uses the pointer for up to a minute, on that app only.
#   test/guide-test.sh "show me how to make the text large" "Text size is Large" [app, or its own small one] [pictures folder]
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=${GUIDE_KEEP:-$(mktemp -d)}; mkdir -p "$work/data"
if [[ ! -x "$work/GuideTest" ]]; then
  sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickGuide")!/' Flick.swift > "$work/Copy.swift"
  sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
  target=(-swift-version 5 -target arm64-apple-macos26.0)
  # A real bundle, because the engine only knows apps that are one.
  small="$work/WatchFixture.app/Contents"; mkdir -p "$small/MacOS"
  print -r -- '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.flick.WatchFixture</string><key>CFBundleName</key><string>WatchFixture</string><key>CFBundleExecutable</key><string>WatchFixture</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$small/Info.plist"
  swiftc $target test/WatchFixture.swift -o "$small/MacOS/WatchFixture" &
  swiftc -O $target engine/main.swift -o "$work/cu" 2>/dev/null &
  swiftc -O $target Foreground.swift -o "$work/Foreground" 2>/dev/null &
  swiftc -j 3 $target "$work/Copy.swift" "$work/Recall.swift" test/GuideTest.swift Assist.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/GuideTest" 2> >(grep -E 'error' >&2)
  wait
fi
cp *.py "$work/"
if [[ $# == 0 ]]; then print "built in $work"; exit; fi
app=${3:-WatchFixture} own=
if [[ $app == WatchFixture ]]; then "$work/WatchFixture.app/Contents/MacOS/WatchFixture" >/dev/null & own=$!; sleep 1.5; fi
code=0; "$work/GuideTest" "$work" "$app" "$1" ${4:-} || code=$?
if [[ -n ${2:-} ]]; then "$work/cu" state "$app" | grep -qF "$2" && print "PASS  it says “$2”" || { print "FAIL  it doesn’t say “$2”"; code=1; }; fi
[[ -z $own ]] || kill $own; [[ -n ${GUIDE_KEEP:-} ]] || rm -rf "$work"; exit $code

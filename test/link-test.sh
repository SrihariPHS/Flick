#!/bin/zsh
# Checks what passes between Flick and Nook over the real socket, with a pretend Nook. Nothing shows on screen but,
# for a moment, Flick's question about a Nook it doesn't know. Takes about a minute, most of it compiling.
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d /tmp/flick-link.XXXXXX); trap 'defaults delete "FlickLink-$$" 2>/dev/null; rm -rf "$work"' EXIT
sed '/^@main struct FlickApp/,$d;s/guard connect else{return}/guard connect \&\& false else{return}/;s/UserDefaults.standard/UserDefaults(suiteName:"FlickLink-'$$'")!/' Flick.swift > "$work/Copy.swift"
sources=()
for f in *.swift; do
  [[ $f == (Flick|Foreground|Hands|Icon|Mend).swift ]] && continue
  sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" "$f" > "$work/$f"; sources+=("$work/$f")
done
inside="$work/Nook.app/Contents/Helpers/Flick.app/Contents" outside="$work/Else.app/Contents"
mkdir -p "$inside/MacOS" "$work/Nook.app/Contents/MacOS" "$outside/MacOS"
swiftc -j 3 -swift-version 5 -target arm64-apple-macos${FLICK_MACOS:-26.0} "$work/Copy.swift" "${sources[@]}" test/LinkTest.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$inside/MacOS/Flick" 2> >(grep -E 'error:' >&2) &
swiftc test/LinkPeer.swift -o "$work/Nook.app/Contents/MacOS/Nook"; wait
plist(){ print -r -- "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>$1</string><key>CFBundleExecutable</key><string>$2</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>"; }
plist test.flick.Flick Flick > "$inside/Info.plist"; plist app.nook.Nook Nook > "$work/Nook.app/Contents/Info.plist"; plist app.nook.Nook Nook > "$outside/Info.plist"
cp "$work/Nook.app/Contents/MacOS/Nook" "$outside/MacOS/Nook"
codesign -fs - "$inside/.." 2>/dev/null; codesign -fs - "$work/Nook.app" 2>/dev/null; codesign -fs - "$work/Else.app" 2>/dev/null
export FLICK_NOTCH_SOCKET=$work/s
ok=0
for mode in new old stranger; do
  nook=$work/Nook.app; [[ $mode == stranger ]] && nook=$work/Else.app
  LINK_MODE=$mode LINK_NOOK=$nook/Contents/MacOS/Nook "$inside/MacOS/Flick" || ok=1
done
exit $ok

#!/bin/zsh
# Setting up a new Mac: what comes next, where the bar rests, signing in and downloading. Asks for no permission.
#   test/setup-test.sh             the checks
#   test/setup-test.sh shots DIR   pictures of every step in both themes
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=$(mktemp -d)
pids=()
trap 'for p in $pids; do kill $p 2>/dev/null || true; done; rm -rf "${work:?}"; defaults delete "FlickSetup-'$$'" 2>/dev/null || true' EXIT
sed '/^@main struct FlickApp/,$d;s/UserDefaults.standard/UserDefaults(suiteName:"FlickSetup-'$$'")!/' Flick.swift > "$work/Copy.swift"
sed "s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work\")|" Recall.swift > "$work/Recall.swift"
swiftc -DSETUP_TEST -j 6 -swift-version 5 -target arm64-apple-macos26.0 "$work/Copy.swift" "$work/Recall.swift" test/SetupTest.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Assist.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/SetupTest" 2> >(grep -E 'error' >&2)
if [[ ${1:-} == shots ]]; then
  # In a bundle of its own, so the icon in the pictures is Flick's.
  app="$work/Flick.app/Contents"; mkdir -p "$app/MacOS" "$app/Resources"; cp "$work/SetupTest" "$app/MacOS/Flick"; cp Flick.icns "$app/Resources/"
  print '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.flick.setup-test</string><key>CFBundleExecutable</key><string>Flick</string><key>CFBundleIconFile</key><string>Flick.icns</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' > "$app/Info.plist"
  "$app/MacOS/Flick" --shots "${2:?folder}" & one=$!; "$app/MacOS/Flick" --shots "$2" dark; wait $one
  exit
fi
mkdir "$work/web"; head -c 3000000 /dev/urandom > "$work/web/file.bin"; shasum -a 256 < "$work/web/file.bin" | cut -d' ' -f1 > "$work/web/file.sum"
print '#!/bin/sh\necho hello' > "$work/tool"; tar -czf "$work/web/tool.tar.gz" -C "$work" tool; shasum -a 256 < "$work/web/tool.tar.gz" | cut -d' ' -f1 > "$work/web/tool.sum"
mkfifo "$work/hold"; sleep 300 > "$work/hold" & pids+=($!)
python3 test/setup_server.py "$work/web" < "$work/hold" > "$work/port" & pids+=($!)
for _ in {1..50}; do [[ -s "$work/port" ]] && break; sleep 0.1; done
cp test/fake_codex.py "$work/codex"
"$work/SetupTest" "http://127.0.0.1:$(<"$work/port")" "$work/codex"

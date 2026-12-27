#!/bin/zsh
# cu-core 3 the way Flick uses it, against a test app that logs what really reached it. No model is used.
# Needs an unlocked Mac and a terminal with Accessibility. Stays behind your apps.
# test/cu3-test.sh front checks work in front instead, and takes the pointer for half a minute.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d); work=${work:A}; trap 'pkill -f "$work/FlickFixture" || true; rm -rf "$work"' EXIT
app="$work/FlickFixture.app/Contents"; mkdir -p "$app/MacOS"
swiftc -O -swift-version 5 -parse-as-library test/EngineFixture.swift -o "$app/MacOS/FlickFixture" &
swiftc -O -whole-module-optimization -swift-version 5 engine/cu3/*.swift -o "$work/cu3" &
if [[ ${1:-} == front ]]; then
  swiftc -O -whole-module-optimization -swift-version 5 engine/main.swift -o "$work/cu" &
  swiftc -O Foreground.swift -o "$work/Foreground" &
fi
wait
cat > "$app/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.srihari.FlickFixture</string><key>CFBundleName</key><string>FlickFixture</string><key>CFBundleExecutable</key><string>FlickFixture</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>14.0</string></dict></plist>
P
codesign -s - --force "$work/FlickFixture.app"
if [[ ${1:-} == front ]]; then python3 test/cu3_front.py "$work"; exit; fi
FLICK_FIXTURE_LOG="$work/log.json" python3 test/cu3_check.py "$work/cu3" "$work/FlickFixture.app"

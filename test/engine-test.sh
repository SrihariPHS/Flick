#!/bin/zsh
# Every kind of step of Flick's own Mac controls, against a test app that logs what really reached it.
# Needs a terminal with Accessibility. Leaves your apps alone and stays behind them.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d); work=${work:A}; trap 'pkill -f "$work/FlickFixture" || true; pkill -f "$work/KeySink" || true; pkill -f "$work/FlickTextEdit" || true; rm -rf "$work"' EXIT
app="$work/FlickFixture.app/Contents"; mkdir -p "$app/MacOS"
swiftc -O -swift-version 5 -parse-as-library test/EngineFixture.swift -o "$app/MacOS/FlickFixture"
cat > "$app/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.srihari.FlickFixture</string><key>CFBundleName</key><string>FlickFixture</string><key>CFBundleExecutable</key><string>FlickFixture</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>14.0</string></dict></plist>
P
codesign -s - --force "$work/FlickFixture.app"
swiftc -O -whole-module-optimization -swift-version 5 engine/main.swift -o "$work/cu"
swiftc -swift-version 5 test/KeySink.swift -o "$work/KeySink"
FLICK_FIXTURE_LOG="$work/log.json" python3 test/engine_check.py "$work/cu" "$work/FlickFixture.app" "$work/KeySink"

# TextEdit under another name, so nothing here ever opens beside your documents.
edit="$work/FlickTextEdit.app"; cp -R /System/Applications/TextEdit.app "$edit"
for k in CFBundleName CFBundleDisplayName; do /usr/libexec/PlistBuddy -c "Delete :$k" "$edit/Contents/Info.plist" 2>/dev/null || true; /usr/libexec/PlistBuddy -c "Add :$k string FlickTextEdit" "$edit/Contents/Info.plist"; done
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.srihari.FlickTextEdit" "$edit/Contents/Info.plist"
find "$edit/Contents/Resources" -name "InfoPlist.*" -exec mv {} "$work" \;
cat > "$work/sandbox" <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.files.user-selected.read-write</key><true/></dict></plist>
P
codesign -f -s - --entitlements "$work/sandbox" "$edit" 2>/dev/null
python3 test/engine_files.py "$work/cu" "$edit" "$work/files"

#!/bin/zsh
set -eu
cd "${0:A:h}"
dest="${FLICK_DEST:-$HOME/Applications/Flick.app}/Contents"
mkdir -p "$dest"/{MacOS,Resources}
source runtime/flags.sh
# macOS ties Accessibility to the signature. An ad hoc signature changes with every
# build, so use a "Flick Local Signing" certificate when this Mac has one.
sign=$(security find-identity -p codesigning ${FLICK_KEYCHAIN:-} 2>/dev/null | awk '/"Flick Local Signing"/{print $2; exit}')
chain=(); if [[ -n ${FLICK_KEYCHAIN:-} ]]; then chain=(--keychain "$FLICK_KEYCHAIN"); fi
sign=${sign:--}
swiftc -swift-version 5 -target arm64-apple-macos26.0 Flick.swift Companion.swift Quick.swift Ink.swift Voice.swift Activity.swift Context.swift Calls.swift Welcome.swift Recall.swift Parakeet.swift "${flags[@]}" -o "$dest/MacOS/Flick"
swiftc Foreground.swift -o "$dest/Resources/Foreground"
swiftc -O -whole-module-optimization -swift-version 5 engine/main.swift -o "$dest/Resources/cu"
for tool in Foreground cu; do codesign --force --sign "$sign" $chain "$dest/Resources/$tool"; done
cp Flick.icns "$dest/Resources/"
cp agent.py live.py claude_lane.py bridge.py outcomes.py ink.py foreground.py "$dest/Resources/"
cat > "$dest/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.flickpreview.Flick</string>
<key>CFBundleExecutable</key><string>Flick</string>
<key>CFBundleIconFile</key><string>Flick.icns</string>
<key>CFBundleName</key><string>Flick</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Listen continuously in voice mode and transcribe on this Mac using the selected Parakeet model.</string>
</dict></plist>
EOF
codesign --force --sign "$sign" $chain "$dest/.."

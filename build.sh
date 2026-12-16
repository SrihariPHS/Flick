#!/bin/zsh
set -eu
cd "${0:A:h}"
dest="${FLICK_DEST:-$HOME/Applications/Flick.app}/Contents"
mkdir -p "$dest"/{MacOS,Resources}
source runtime/flags.sh
swiftc -swift-version 5 -target arm64-apple-macos26.0 Flick.swift Companion.swift Quick.swift Ink.swift Voice.swift Activity.swift Context.swift Recall.swift Parakeet.swift "${flags[@]}" -o "$dest/MacOS/Flick"
swiftc Foreground.swift -o "$dest/Resources/Foreground"
codesign --force --sign - "$dest/Resources/Foreground"
cp Flick.icns "$dest/Resources/"
cp agent.py bridge.py outcomes.py ink.py foreground.py "$dest/Resources/"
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
codesign --force --sign - "$dest/.."

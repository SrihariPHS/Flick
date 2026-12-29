#!/bin/zsh
set -eu
cd "${0:A:h}"
dest="${FLICK_DEST:-$HOME/Applications/Flick.app}/Contents"
mkdir -p "$dest"/{MacOS,Resources}
source runtime/flags.sh
zsh speaker-runtime.sh
# macOS ties Accessibility to the signature. An ad hoc signature changes with every
# build, so use a "Flick Local Signing" certificate when this Mac has one.
sign=$(security find-identity -p codesigning ${FLICK_KEYCHAIN:-} 2>/dev/null | awk '/"Flick Local Signing"/{print $2; exit}')
chain=(); if [[ -n ${FLICK_KEYCHAIN:-} ]]; then chain=(--keychain "$FLICK_KEYCHAIN"); fi
sign=${sign:--}
# The controls compile beside the app.
building=()
swiftc -O -swift-version 5 agent/*.swift -o "$dest/Resources/flick-agent" & building+=($!)
swiftc -O -whole-module-optimization -swift-version 5 engine/main.swift -o "$dest/Resources/cu" & building+=($!)
swiftc -O -whole-module-optimization -swift-version 5 engine/cu3/*.swift -o "$dest/Resources/cu3" & building+=($!)
swiftc -O -whole-module-optimization -j 3 -swift-version 5 -target arm64-apple-macos27.2 Flick.swift Companion.swift Quick.swift OutputVolume.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Follow.swift Settings.swift Servers.swift Context.swift Calls.swift Welcome.swift Recall.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$dest/MacOS/Flick"
for one in $building; do wait $one; done
for tool in cu cu3 flick-agent; do codesign --force --sign "$sign" $chain "$dest/Resources/$tool"; done
mkdir -p "$dest/Frameworks" "$dest/Resources/Speaker"
cp runtime/build/speaker/*.dylib "$dest/Frameworks/"
cp runtime/build/speaker/speaker.onnx "$dest/Resources/"
cp ThirdParty/Speaker/*.txt "$dest/Resources/Speaker/"
for lib in "$dest"/Frameworks/*.dylib; do codesign --force --sign "$sign" $chain "$lib"; done
cp ThirdParty/Freefall/LICENSE "$dest/Resources/Freefall-LICENSE.txt"
cp install.sh "$dest/Resources/"
cp Flick.icns "$dest/Resources/"
# What earlier versions left here.
rm -rf "$dest"/Resources/{*.py(N),Foreground,ThirdParty,__pycache__}
cat > "$dest/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.srihari.Flick</string>
<key>CFBundleVersion</key><string>2.1.0</string>
<key>CFBundleShortVersionString</key><string>2.1.0</string>
<key>CFBundleExecutable</key><string>Flick</string>
<key>CFBundleIconFile</key><string>Flick.icns</string>
<key>CFBundleName</key><string>Flick</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Listen continuously in voice mode and transcribe on this Mac using the selected Parakeet model.</string>
</dict></plist>
EOF
codesign --force --sign "$sign" $chain "$dest/.."

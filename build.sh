#!/bin/zsh
set -eu
cd "${0:A:h}"
# Never into the installed Flick unless that is asked for: half a build there is a broken app.
dest="${FLICK_DEST:-$PWD/dist/Flick.app}/Contents"
mkdir -p "$dest"/{MacOS,Resources}
source runtime/flags.sh
zsh speech-runtime.sh
zsh speaker-runtime.sh
zsh python-runtime.sh
# FLICK_BLOOD=1 adds `sizes`, which measures folders faster. It needs a 122 MB compiler, so nobody gets it unasked.
if [[ ${FLICK_BLOOD:-} == 1 ]]; then zsh blood-runtime.sh; fi
# The oldest macOS it runs on, its version, and its identifier (another one keeps a test build apart from the real Flick).
macos=${FLICK_MACOS:-26.0} version=${FLICK_VERSION:-2.2.0} id=${FLICK_ID:-local.srihari.Flick}
target=(-target arm64-apple-macos$macos)
# macOS ties Accessibility to the signature. An ad hoc signature changes with every
# build, so use a "Flick Local Signing" certificate when this Mac has one.
sign=$(security find-identity -p codesigning ${FLICK_KEYCHAIN:-} 2>/dev/null | awk '/"Flick Local Signing"/{print $2; exit}')
chain=()
if [[ -n ${FLICK_KEYCHAIN:-} ]]; then
  chain=(--keychain "$FLICK_KEYCHAIN")
  # codesign only finds a key whose keychain is on your search list, whatever --keychain says. It is there while this
  # runs, and the list goes back to what it was.
  listed=(${(f)"$(security list-keychains -d user | sed -E 's/^ *"//;s/"$//')"})
  if [[ -z ${listed[(r)$FLICK_KEYCHAIN]:-} ]]; then
    security list-keychains -d user -s $listed "$FLICK_KEYCHAIN"
    trap 'security list-keychains -d user -s $listed' EXIT
    trap 'exit 130' INT TERM
  fi
fi
sign=${FLICK_SIGN:-${sign:--}}
# The app and its helpers don’t need each other to compile, so they do it side by side.
building=()
swiftc -O -swift-version 5 $target agent/*.swift -o "$dest/Resources/flick-agent" & building+=($!)
swiftc -O $target Mend.swift -o "$dest/Resources/Mend" & building+=($!)
swiftc -O -parse-as-library -swift-version 5 $target Hands.swift -o "$dest/Resources/Hands" & building+=($!)
swiftc -O -whole-module-optimization -swift-version 5 $target engine/main.swift -o "$dest/Resources/cu" & building+=($!)
swiftc -O -whole-module-optimization -swift-version 5 $target engine/cu3/*.swift -o "$dest/Resources/cu3" & building+=($!)
swiftc -O -whole-module-optimization -j 3 -swift-version 5 $target Flick.swift Assist.swift Companion.swift Quick.swift OutputVolume.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift BackgroundView.swift Options.swift Later.swift Make.swift Follow.swift Settings.swift Servers.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Recall.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$dest/MacOS/Flick"
for one in $building; do wait $one; done
rm -f "$dest/Resources/sizes"; tools=(cu cu3 flick-agent Mend Hands)
if [[ ${FLICK_BLOOD:-} == 1 ]]; then cp runtime/build/blood/sizes "$dest/Resources/"; tools+=(sizes); fi
for tool in $tools; do codesign --force --sign "$sign" $chain "$dest/Resources/$tool"; done
mkdir -p "$dest/Frameworks" "$dest/Resources/Speaker"
cp runtime/build/speaker/*.dylib "$dest/Frameworks/"
cp runtime/build/speaker/speaker.onnx "$dest/Resources/"
cp ThirdParty/Speaker/*.txt "$dest/Resources/Speaker/"
for lib in "$dest"/Frameworks/*.dylib; do codesign --force --sign "$sign" $chain "$lib"; done
cp ThirdParty/Freefall/LICENSE "$dest/Resources/Freefall-LICENSE.txt"
cp install.sh "$dest/Resources/"
# Synced in place, so a rebuild over an older copy ends up the same as a fresh one.
rsync -a --delete runtime/build/python/python/ "$dest/Resources/python/"
cp "$dest/Resources/python/lib/python3.13/LICENSE.txt" "$dest/Resources/Python-LICENSE.txt"
find "$dest/Resources/python" \( -name '*.so' -o -name python3 \) -type f -print0 | xargs -0 codesign --force --sign "$sign" $chain
cp Flick.icns "$dest/Resources/"
# What earlier versions left here.
rm -rf "$dest"/Resources/{*.py(N),Foreground,ThirdParty,__pycache__,menu.txt}
# Flick's own abilities, and the list of them that the AI is given.
for part in kit kit_host desk arithmetic coach escalate files hands journal later make memory mend papers person switches taught video watch weather web; do cp $part.py "$dest/Resources/"; done
# Compiled once here: nothing may be written inside the signed app, so every start would do it again.
(cd "$dest/Resources" && python/bin/python3 -m compileall -q -l --invalidation-mode unchecked-hash . && PYTHONDONTWRITEBYTECODE=1 FLICK_DATA=$(mktemp -d) python/bin/python3 kit_host.py menu > menu.txt && [[ -s menu.txt ]])
cat > "$dest/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>Flick</string>
<key>CFBundleIconFile</key><string>Flick.icns</string>
<key>CFBundleName</key><string>Flick</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>$macos</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Flick listens while you talk to it. Your voice is turned into words on this Mac.</string>
</dict></plist>
EOF
codesign --force --sign "$sign" $chain "$dest/.."

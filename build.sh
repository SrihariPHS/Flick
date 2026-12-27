#!/bin/zsh
set -eu
cd "${0:A:h}"
dest="${FLICK_DEST:-$HOME/Applications/Flick.app}/Contents"
mkdir -p "$dest"/{MacOS,Resources}
source runtime/flags.sh
zsh speech-runtime.sh
zsh speaker-runtime.sh
zsh python-runtime.sh
# FLICK_BLOOD=1 adds `sizes`, which measures folders faster. It needs a 122 MB compiler, so nobody gets it unasked.
if [[ ${FLICK_BLOOD:-} == 1 ]]; then zsh blood-runtime.sh; fi
# The oldest macOS it runs on, its version, and its identifier (another one keeps a test build apart from the real Flick).
macos=${FLICK_MACOS:-26.0} version=${FLICK_VERSION:-1.0.0} id=${FLICK_ID:-local.srihari.Flick} name=${FLICK_NAME:-Flick}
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
jobs=()
swiftc -O $target Foreground.swift -o "$dest/Resources/Foreground" & jobs+=($!)
swiftc -O $target Mend.swift -o "$dest/Resources/Mend" & jobs+=($!)
swiftc -O -parse-as-library -swift-version 5 $target Hands.swift -o "$dest/Resources/Hands" & jobs+=($!)
swiftc -O -whole-module-optimization -swift-version 5 $target engine/main.swift -o "$dest/Resources/cu" & jobs+=($!)
swiftc -O -whole-module-optimization -swift-version 5 $target engine/cu3/*.swift -o "$dest/Resources/cu3" & jobs+=($!)
swiftc -O -whole-module-optimization -j 3 -swift-version 5 $target Flick.swift Assist.swift Companion.swift Quick.swift Ink.swift OutputVolume.swift Voice.swift Notch.swift Activity.swift Pill.swift Flicks.swift Markup.swift Coach.swift Watch.swift Follow.swift Settings.swift Context.swift Calls.swift Setup.swift Guide.swift Welcome.swift Recall.swift Parakeet.swift Speaker.swift CallHealth.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$dest/MacOS/Flick"
for job in $jobs; do wait $job; done
rm -f "$dest/Resources/sizes"; tools=(Foreground Mend Hands cu cu3)
if [[ ${FLICK_BLOOD:-} == 1 ]]; then cp runtime/build/blood/sizes "$dest/Resources/"; tools+=(sizes); fi
for tool in $tools; do codesign --force --sign "$sign" $chain "$dest/Resources/$tool"; done
mkdir -p "$dest/Frameworks" "$dest/Resources/Speaker"
cp runtime/build/speaker/*.dylib "$dest/Frameworks/"
cp runtime/build/speaker/speaker.onnx "$dest/Resources/"
cp ThirdParty/Speaker/*.txt "$dest/Resources/Speaker/"
for lib in "$dest"/Frameworks/*.dylib; do codesign --force --sign "$sign" $chain "$lib"; done
cp ThirdParty/Freefall/LICENSE "$dest/Resources/Freefall-LICENSE.txt"
mkdir -p "$dest/Resources/ThirdParty/Freefall/freefall/act"
cp ThirdParty/Freefall/freefall/*.py "$dest/Resources/ThirdParty/Freefall/freefall/"
cp ThirdParty/Freefall/freefall/act/*.py "$dest/Resources/ThirdParty/Freefall/freefall/act/"
cp install.sh "$dest/Resources/"
# The Cua copy carries the driver beside the scripts, which is what switches them over to it.
if [[ $name == "Flick Cua" ]]; then
  zsh cua-driver.sh "${FLICK_CUA_BUILD:?}/pinned"
  cp "$FLICK_CUA_BUILD/pinned/cua-driver" "$dest/Resources/"
  cp ThirdParty/CuaDriver/LICENSE "$dest/Resources/CuaDriver-LICENSE.txt"
  cp ThirdParty/CuaDriver/THIRD_PARTY_NOTICES.md "$dest/Resources/CuaDriver-NOTICES.md"
  codesign --force --sign "$sign" $chain "$dest/Resources/cua-driver"
fi
# Synced in place, so a rebuild over an older copy ends up the same as a fresh one.
rsync -a --delete runtime/build/python/python/ "$dest/Resources/python/"
cp "$dest/Resources/python/lib/python3.13/LICENSE.txt" "$dest/Resources/Python-LICENSE.txt"
find "$dest/Resources/python" \( -name '*.so' -o -name python3 \) -type f -print0 | xargs -0 codesign --force --sign "$sign" $chain
cp Flick.icns "$dest/Resources/"
cp *.py "$dest/Resources/"
# Compiled once here, for the same reason: nothing may be written inside the signed app, so every start would do it again.
(cd "$dest/Resources" && rm -rf __pycache__ && python/bin/python3 -m compileall -q -l --invalidation-mode unchecked-hash .)
cat > "$dest/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>Flick</string>
<key>CFBundleIconFile</key><string>Flick.icns</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>$macos</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Flick listens while you talk to it. Your voice is turned into words on this Mac.</string>
</dict></plist>
EOF
codesign --force --sign "$sign" $chain "$dest/.."

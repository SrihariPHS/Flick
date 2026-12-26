#!/bin/bash
# The Mac install line against small stand-ins for Flick: installing, updating, going back, removing. All in a temporary
# folder, with its own home, so it is safe on a Mac that has Flick.
set -uo pipefail
cd "$(dirname "$0")/.."
work=$(cd "$(mktemp -d)" && pwd -P)
app="$work/Applications/Flick.app" web="$work/web"
trap 'pkill -f "^$app/Contents/MacOS/Flick" 2>/dev/null; rm -rf "${work:?}"' EXIT
mkdir -p "$work/home" "$web/v1" "$web/v2" "$web/v3"
export HOME="$work/home" FLICK_HOME="$work/home/.flick" FLICK_DEST="$app" FLICK_KEEP_ACCESS=1 FLICK_TEST_ID=local.flick.install-test FLICK_LATEST="file://$web/latest.txt" FLICK_DOWNLOADS="file://$web"
failed=0
check() { if eval "$2"; then echo "  ok   $1"; else echo "FAIL   $1"; failed=$((failed + 1)); fi; }
cat >"$work/stub.swift" <<'S'
import AppKit
let v=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as! String
if CommandLine.arguments.contains("--version") {print("Flick \(v)");exit(0)}
NSApplication.shared.setActivationPolicy(.accessory);NSApplication.shared.run()
S
swiftc "$work/stub.swift" -o "$work/stub" || exit 1
make_app() { # version folder [claimed version]
  local a="$work/make/Flick.app"; rm -rf "${work:?}/make"; mkdir -p "$a/Contents/MacOS"; cp "$work/stub" "$a/Contents/MacOS/Flick"
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.flick.install-test</string><key>CFBundleExecutable</key><string>Flick</string><key>CFBundleShortVersionString</key><string>%s</string><key>LSUIElement</key><true/></dict></plist>' "$1" >"$a/Contents/Info.plist"
  codesign -s - --force "$a" 2>/dev/null; ditto -c -k --keepParent "$a" "$web/$2/Flick-Mac-arm64.zip"
}
row() { echo "mac-arm64 $1 $2 ${3:-$(shasum -a 256 "$web/$2/Flick-Mac-arm64.zip" | cut -d' ' -f1)} Flick-Mac-arm64.zip" >"$web/latest.txt"; }
run() { said=$(bash install.sh "$@" 2>&1); code=$?; }
here() { "$app/Contents/MacOS/Flick" --version 2>/dev/null; }
running() { for _ in {1..40}; do pgrep -f "^$app/Contents/MacOS/Flick$" && return 0; sleep 0.1; done; return 1; }
tidy() { [[ ! -e "$app.new" && ! -e "$app.old" && -z "$(ls -d "$FLICK_HOME"/new.* 2>/dev/null)" ]]; }

make_app 1.0.0 v1; make_app 1.1.0 v2; make_app 9.9.9 v3
row 1.0.0 v1; bash install.sh >"$work/said" 2>&1; code=$?
check "a new Mac gets it" '[[ $code == 0 && $(here) == "Flick 1.0.0" ]] && tidy'
check "and it opens" 'first=$(running)'
bash <(cat install.sh) >"$work/said" 2>&1 </dev/null; check "the same line again says it is up to date" 'grep -q "already the newest" "$work/said"'
mkdir -p "$HOME/Library/Application Support/Flick/models"; echo keep >"$HOME/Library/Application Support/Flick/memory.json"
row 1.1.0 v2 "$(printf '0%.0s' {1..64})"; run
check "a wrong checksum changes nothing" '[[ $code != 0 && $said == *"checksum"* && $(here) == "Flick 1.0.0" ]] && tidy'
check "and the running Flick was left alone" 'kill -0 "$first"'
echo "mac-signer 0000000000000000000000000000000000000000" >"$work/s"; row 1.1.0 v2; cat "$work/s" >>"$web/latest.txt"; run
check "another maker’s signature changes nothing" '[[ $code != 0 && $said == *"same maker"* && $(here) == "Flick 1.0.0" ]] && tidy'
row 2.0.0 v3; run
check "one that isn’t what it says changes nothing" '[[ $code != 0 && $said == *"doesn’t start"* && $(here) == "Flick 1.0.0" ]] && tidy'
row 1.1.0 nowhere "$(printf 'a%.0s' {1..64})"; run
check "a missing download changes nothing" '[[ $code != 0 && $said == *"didn’t finish"* && $(here) == "Flick 1.0.0" ]] && tidy'
FLICK_LATEST="http://127.0.0.1:9/latest.txt" run
check "no internet says so" '[[ $code != 0 && $said == *"internet connection"* && $(here) == "Flick 1.0.0" ]] && tidy'
row 1.1.0 v2; run
check "an update takes its place" '[[ $code == 0 && $(here) == "Flick 1.1.0" ]] && tidy'
check "the old one was closed and the new one opened" '! kill -0 "$first" 2>/dev/null && second=$(running) && [[ $second != "$first" ]]'
check "the last copy is kept" '[[ $("$FLICK_HOME/previous.app/Contents/MacOS/Flick" --version) == "Flick 1.0.0" ]]'
run --previous --no-open
check "there is a way back to it" '[[ $code == 0 && $(here) == "Flick 1.0.0" && $("$FLICK_HOME/previous.app/Contents/MacOS/Flick" --version) == "Flick 1.1.0" ]] && tidy'
check "with settings and memory as they were" '[[ $(cat "$HOME/Library/Application Support/Flick/memory.json") == keep ]]'
run --no-open; check "and the install line goes forward again" '[[ $code == 0 && $(here) == "Flick 1.1.0" ]] && tidy'
rm -f "$FLICK_HOME/installed"; mv "$app" "$app.old"; run --no-open
check "one that was cut off halfway recovers" '[[ $code == 0 && $(here) == "Flick 1.1.0" ]] && tidy'
# A stand-in for tccutil, which like the real one can't reset an app that is gone. Nothing on this Mac is reset.
mkdir "$work/bin"; printf '#!/bin/bash\n[[ -d "$FLICK_DEST" ]] && echo "$@" >"%s/reset"\n' "$work" >"$work/bin/tccutil"; chmod +x "$work/bin/tccutil"
FLICK_KEEP_ACCESS= PATH="$work/bin:$PATH" run --uninstall
check "removing it takes the app and what it fetched" '[[ $code == 0 && ! -e "$app" && ! -e "$HOME/Library/Application Support/Flick/models" ]] && ! pgrep -f "^$app/Contents/MacOS/Flick" >/dev/null'
check "and keeps settings and memory" '[[ $(cat "$HOME/Library/Application Support/Flick/memory.json") == keep ]]'
check "its permissions go before it does" '[[ "$(cat "$work/reset" 2>/dev/null)" == "reset All local.srihari.Flick" ]]'
run --uninstall; check "removing it twice is fine" '[[ $code == 0 ]]'
# Somebody else's app, by the same name and in the same place.
other() { [[ -e "$app/Contents/theirs" ]]; }
make_app 1.0.0 v1; mkdir -p "$(dirname "$app")"; ditto "$work/make/Flick.app" "$app"; touch "$app/Contents/theirs"
plutil -replace CFBundleIdentifier -string com.example.flick "$app/Contents/Info.plist"
row 1.1.0 v2; run --no-open; check "another app of that name is never replaced" '[[ $code != 0 && $said == *"another app called Flick"* ]] && other && tidy'
run --uninstall; check "and never removed" '[[ $code != 0 ]] && other'
mkdir -p "$FLICK_HOME"; mv "$app" "$FLICK_HOME/previous.app"; run --previous --no-open
check "and never put back as Flick" '[[ $code != 0 && ! -e "$app" && -e "$FLICK_HOME/previous.app/Contents/theirs" ]]'
rm -rf "$FLICK_HOME/previous.app"; mkdir -p "$app/Contents"; touch "$app/Contents/theirs"
run --uninstall; check "nor is a folder of that name that says nothing about itself" '[[ $code != 0 ]] && other'
run --no-open; check "which an install leaves alone too" '[[ $code != 0 ]] && other'
if ((failed)); then echo "$failed failed"; exit 1; fi; echo "All passed"

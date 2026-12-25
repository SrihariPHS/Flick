#!/bin/bash
# On a throwaway Mac: takes Apple's developer tools away, runs the real install line against builds served from here, goes
# through setup, updates over itself and uninstalls.   clean.sh SITE OUT
# SITE holds install.sh, drive, fake_codex.py, and 1/ and 2/, each with a latest.txt and its app.
set -uo pipefail
[[ "${CI:-}" == true ]] || { echo "Only for a throwaway Mac: this changes its privacy settings."; exit 1; }
site=$(cd "$1" && pwd) out=$2; mkdir -p "$out"; out=$(cd "$out" && pwd)
failed=0; results="$out/results.txt"
check() { if eval "$2"; then echo "PASS $1" | tee -a "$results"; else echo "FAIL $1" | tee -a "$results"; failed=1; fi; }
drive() { "$site/drive" "$out" "$@" || failed=1; }
allow() { # database service client type [csreq as hex]
  sudo sqlite3 "$1" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier_type,indirect_object_identifier,flags) VALUES ('$2','$3',$4,2,4,1,${5:-NULL},0,'UNUSED',0)"
}
system="/Library/Application Support/com.apple.TCC/TCC.db"
chmod +x "$site/drive" "$site/fake_codex.py"
for s in kTCCServiceAccessibility kTCCServiceScreenCapture kTCCServicePostEvent; do allow "$system" $s "$site/drive" 1; allow "$system" $s /bin/bash 1; done
# What a Flick signed with another key leaves behind: an entry that is on and does nothing.
old=$(echo 'identifier "local.srihari.Flick" and certificate leaf = H"0000000000000000000000000000000000000001"' | csreq -r- -b "$out/old.csreq" && xxd -p "$out/old.csreq" | tr -d '\n'); rm -f "$out/old.csreq"
allow "$system" kTCCServiceAccessibility local.srihari.Flick 0 "X'$old'"
sudo pkill -x tccd; sleep 1
# Someone who may change settings here, with a password this knows.
export FLICK_ADMIN=flickadmin FLICK_PASSWORD="flick-$RANDOM$RANDOM"
sudo sysadminctl -addUser "$FLICK_ADMIN" -fullName "Flick Admin" -password "$FLICK_PASSWORD" -admin 2>&1 | grep -v "$FLICK_PASSWORD"
check "there is an administrator to ask" 'dseditgroup -o checkmember -m "$FLICK_ADMIN" admin >/dev/null'
# macOS fills in the name of whoever is signed in and asks for their password. If that can be set here, only the password is typed.
me=$(stat -f %Su /dev/console)
sudo dscl . -passwd "/Users/$me" "$FLICK_PASSWORD" </dev/null >/dev/null 2>&1
if dseditgroup -o checkmember -m "$me" admin >/dev/null && dscl . -authonly "$me" "$FLICK_PASSWORD" >/dev/null 2>&1; then FLICK_ADMIN=; echo "INFO signs in as $me, with a password of its own"; else echo "INFO the password of $me can't be set, so the other administrator is typed in"; fi
defaults write com.apple.universalaccess reduceMotion -bool false 2>/dev/null

# The bundled Python serves the builds, because in a moment this Mac has no other.
mkdir "$site/py"; ditto -x -k "$site/1/Flick-Mac-arm64.zip" "$site/py"
"$site/py/Flick.app/Contents/Resources/python/bin/python3" -m http.server 8017 --bind 127.0.0.1 --directory "$site" >/dev/null 2>&1 & server=$!
unset DEVELOPER_DIR
# Moved to where nothing looks, not deleted: that takes minutes for a few hundred thousand files.
gone=/private/var/flick-gone; sudo mkdir -p "$gone"; sudo mv /Library/Developer/CommandLineTools /Applications/Xcode*.app "$gone/"; sudo xcode-select --reset 2>/dev/null
sudo rm -f /usr/local/bin/python3* /opt/homebrew/bin/python3*
# Asked this way, macOS doesn't offer to install them.
check "this Mac has no developer tools" '! xcode-select -p >/dev/null 2>&1 && ! ls /usr/local/bin/python3 /opt/homebrew/bin/python3 >/dev/null 2>&1'
check "and no Codex" '! ls ~/.local/bin/codex /opt/homebrew/bin/codex /usr/local/bin/codex 2>/dev/null'
defaults delete -g AppleInterfaceStyle 2>/dev/null
pkill -x "System Settings"; pkill -x Terminal
line() { curl -fsSL http://127.0.0.1:8017/install.sh | FLICK_LATEST=http://127.0.0.1:8017/$1/latest.txt FLICK_DOWNLOADS=http://127.0.0.1:8017/$1 bash -s -- "${@:2}"; }
export FLICK_APP=/Applications/Flick.app FAKE_CODEX="$site/py/codex"
printf '#!/bin/bash\nexec "%s" "%s"\n' "$site/py/Flick.app/Contents/Resources/python/bin/python3" "$site/fake_codex.py" >"$FAKE_CODEX"; chmod +x "$FAKE_CODEX"

began=$SECONDS
line 1; code=$?
check "the install line works ($((SECONDS - began)) s)" '[[ $code == 0 && -d "$FLICK_APP" ]]'
check "macOS is happy with the app" 'codesign --verify --deep --strict "$FLICK_APP"'
cat >"$site/grant" <<GRANT
#!/bin/bash
sudo sqlite3 "$system" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier_type,indirect_object_identifier,flags) VALUES ('kTCCServiceAccessibility','local.srihari.Flick',0,2,4,1,X'$(codesign -d -r- "$FLICK_APP" 2>/dev/null | sed 's/^designated => //' | csreq -r- -b "$out/now.csreq" && xxd -p "$out/now.csreq" | tr -d '\n')',0,'UNUSED',0)"
sudo pkill -x tccd
GRANT
rm -f "$out/now.csreq"; chmod +x "$site/grant"; export FLICK_GRANT="$site/grant"
drive hello bar drag microphone account resume
defaults write -g AppleInterfaceStyle Dark; osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' 2>/dev/null
drive first removed
pkill -x "System Settings"
# Allowed again with the switch a moment ago, by the key it is signed with, then updated.
given() { sudo sqlite3 "$system" "select auth_value from access where client='local.srihari.Flick' and service='kTCCServiceAccessibility'"; }
[[ $(given) == 2 ]] || { "$FLICK_GRANT"; echo "INFO allowed by hand before the update: $(given)"; }
before=$("$FLICK_APP/Contents/MacOS/Flick" --version)
line 2; code=$?; after=$("$FLICK_APP/Contents/MacOS/Flick" --version)
check "the same line updates it ($before to $after)" '[[ $code == 0 && "$before" != "$after" ]]'
drive updated
line 2 --uninstall; code=$?
check "and removes it" '[[ $code == 0 && ! -e "$FLICK_APP" ]] && ! pgrep -x Flick >/dev/null'
check "with its permissions" '[[ -z "$(sudo sqlite3 "$system" "select service from access where client='"'"'local.srihari.Flick'"'"'")" ]]'
echo "INFO macOS, asked to reset an app it can't find: $(tccutil reset All local.flick.not-here 2>&1)"
check "settings and memory stay" '[[ -d "$HOME/Library/Application Support/Flick" && ! -e "$HOME/Library/Application Support/Flick/codex" ]]'
kill $server
echo; cat "$results"; exit $failed

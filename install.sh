#!/bin/bash
# Install Flick, or update it.
#
#   curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash
#
# It fetches the ready-made app that latest.txt names, checks it against the SHA-256 there and that it starts, then puts
# it in Applications and opens it. Your last copy goes back if anything is wrong. Nothing needs sudo or Apple's
# developer tools. Settings, memory and permissions stay as they are.
#
# Options (after "bash -s --"):
#   --source      build it on this Mac instead (needs Apple's Command Line Tools and a few minutes)
#   --no-open     install without opening Flick
#   --previous    go back to the copy the last update replaced
#   --uninstall   remove Flick, what it fetched and its permissions. Settings and memory are kept
set -euo pipefail

repo=SrihariPHS/Flick
id=local.srihari.Flick

main() {
  local open=1 remove=0 source=0 back=0
  for option in "$@"; do
    case "$option" in
      --source) source=1 ;;
      --no-open) open=0 ;;
      --uninstall) remove=1 ;;
      --previous) back=1 ;;
      --small-speech) ;; # Flick fetches the small speech model itself now.
      *) die "Unknown option: $option" ;;
    esac
  done
  [[ "$(uname -s)" == Darwin ]] || die "This line is for a Mac. For Windows, see https://github.com/$repo"

  home="${FLICK_HOME:-$HOME/.flick}" data="$HOME/Library/Application Support/Flick" app=$(place) work=""
  # Another app may have the same name. It is never replaced or removed.
  theirs "$app" && die "There is another app called Flick in $(dirname "$app"), not this one. Move or rename it, then run this again. Nothing was changed."
  if ((remove)); then uninstall; return; fi

  if ((back)); then
    [[ -d "$home/previous.app" ]] || die "There is no earlier Flick on this Mac to go back to."
    codesign --verify --deep --strict "$home/previous.app" 2>/dev/null || die "The earlier Flick is damaged. Nothing was changed."
    theirs "$home/previous.app" && die "The app kept there isn’t this Flick. Nothing was changed."
    # The one it replaces is kept in turn, so the same line goes forward again.
    work=$(mktemp -d "$home/new.XXXXXX"); trap 'rm -rf "${work:?}"' EXIT
    ditto "$home/previous.app" "$work/Flick.app"; swap "$work/Flick.app"; rm -f "$home/installed"
    say "The Flick you had before is back, with your settings. Run the install line to return to the newest."
    ((!open)) || open "$app"
    return
  fi

  # A Terminal running under Rosetta says x86_64 on Apple silicon too, so ask the chip.
  [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] || die "Flick needs a Mac with an Apple chip (M1 or newer). This one has an Intel chip."
  (( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || die "Flick needs macOS 26 or newer. This Mac has $(sw_vers -productVersion). You can update it in System Settings, General, Software Update."
  mkdir -p "$home" "$(dirname "$app")"
  [[ -w "$(dirname "$app")" ]] || die "Flick can’t write to $(dirname "$app"). Sign in as someone who can, or remove the Flick that is there."
  (( $(df -k "$home" | awk 'NR==2{print $4}') > 1000000 )) || die "Flick needs 1 GB of free space. Make some room, then run this again."

  work=$(mktemp -d "$home/new.XXXXXX")
  trap 'rm -rf "${work:?}"' EXIT
  if ((source)) || [[ -n "${FLICK_SOURCE:-}" ]]; then from_source; else ready_made; fi
  if [[ -n "${current:-}" ]]; then
    say "Flick $current is already the newest version."
  else
    swap "$work/Flick.app"
    [[ -z "${sum:-}" ]] || echo "$sum" >"$home/installed"
    say "Flick is in $(dirname "$app")."
  fi
  if ((open)); then
    open "$app"
    say "Opening it now. It shows you the rest."
  fi
}

say() { printf '\033[1m›\033[0m %s\n' "$*"; }
die() { printf '\nFlick: %s\n' "$*" >&2; exit 1; }

# Whether this is something else that happens to have the name. Only what is known to be Flick is ever replaced or removed:
# by what it says it is, or, when that is damaged, by Flick's own parts still being inside.
theirs() {
  local name
  [[ -e "$1" ]] || return 1
  name=$(defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null) || name=
  if [[ -n "$name" ]]; then [[ "$name" != "$id" && "$name" != "${FLICK_TEST_ID:-}" ]]; return; fi
  # The newest one has flick-agent, those before it a bridge.
  [[ ! -f "$1/Contents/Resources/flick-agent" && ( ! -f "$1/Contents/Resources/bridge.py" || ! -f "$1/Contents/Resources/foreground.py" ) ]]
}

# Where Flick is already, or Applications.
place() {
  if [[ -n "${FLICK_DEST:-}" ]]; then echo "$FLICK_DEST"; return; fi
  local at
  for at in "$HOME/Applications/Flick.app" /Applications/Flick.app; do
    if [[ "$(defaults read "$at/Contents/Info" CFBundleIdentifier 2>/dev/null)" == "$id" ]]; then echo "$at"; return; fi
  done
  if [[ -w /Applications ]]; then echo /Applications/Flick.app; else echo "$HOME/Applications/Flick.app"; fi
}

fetch() { # url file [show progress]
  local look=(-sS)
  [[ -z "${3:-}" || ! -t 2 ]] || look=(-#)
  curl -q -fL "${look[@]}" --connect-timeout 15 --retry 3 -o "$2" "$1"
}

ready_made() {
  say "Getting Flick"
  fetch "${FLICK_LATEST:-https://raw.githubusercontent.com/$repo/main/latest.txt}" "$work/latest.txt" 2>/dev/null \
    || die "Couldn’t reach GitHub. Check your internet connection, then run this again."
  local what version tag file signer
  read -r what version tag sum file < <(grep '^mac-arm64 ' "$work/latest.txt" || true) || true
  if [[ -z "${file:-}" ]]; then
    say "There is no ready-made Flick for Mac yet, so this builds it here."
    from_source; return
  fi
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || die "The list of versions is damaged. Nothing was changed."
  if [[ -d "$app" && "$(cat "$home/installed" 2>/dev/null)" == "$sum" ]] && codesign --verify --deep --strict "$app" 2>/dev/null; then current="$version"; return; fi
  fetch "${FLICK_DOWNLOADS:-https://github.com/$repo/releases/download}/$tag/$file" "$work/Flick.zip" show \
    || die "The download didn’t finish. Check your internet connection, then run this again."
  echo "$sum  $work/Flick.zip" | shasum -a 256 -c - >/dev/null 2>&1 || die "The download doesn’t match its checksum, so it wasn’t used. Nothing was changed. Run this again."
  ditto -x -k "$work/Flick.zip" "$work" || die "The download couldn’t be opened. Nothing was changed."
  codesign --verify --deep --strict "$work/Flick.app" 2>/dev/null || die "The new Flick didn’t pass its signature check. Nothing was changed."
  # macOS keeps your permissions for as long as Flick is signed with the same key.
  signer=$(awk '$1=="mac-signer"{print $2}' "$work/latest.txt")
  if [[ -n "$signer" ]]; then
    codesign --verify -R="certificate leaf = H\"$signer\"" "$work/Flick.app" 2>/dev/null || die "The new Flick isn’t signed by the same maker. Nothing was changed."
  fi
  [[ "$("$work/Flick.app/Contents/MacOS/Flick" --version 2>/dev/null)" == "Flick $version" ]] || die "The new Flick doesn’t start on this Mac. Nothing was changed."
}

quit() {
  local pids
  pids=$(pgrep -f "^$app/Contents/MacOS/Flick" || true)
  [[ -n "$pids" ]] || return 0
  kill $pids 2>/dev/null || true
  for _ in {1..50}; do kill -0 $pids 2>/dev/null || return 0; sleep 0.1; done
  kill -9 $pids 2>/dev/null || true
}

# Both moves are within one folder, so there is never half a Flick there.
swap() {
  local fresh="$app.new" old="$app.old"
  rm -rf "${fresh:?}"
  ditto "$1" "$fresh" || { rm -rf "${fresh:?}"; die "Couldn’t write to $(dirname "$app"). Nothing was changed."; }
  # An update that was cut off here before may have left the only good copy aside.
  if [[ -d "$old" && ! -d "$app" ]]; then mv "$old" "$app"; fi
  rm -rf "${old:?}"
  quit
  [[ ! -d "$app" ]] || mv "$app" "$old"
  if ! mv "$fresh" "$app"; then
    [[ ! -d "$old" ]] || mv "$old" "$app"
    die "Couldn’t put the new Flick in place. The one you had is still there."
  fi
  # The earlier copy gives way only once this one is beside it.
  if [[ -d "$old" ]]; then
    rm -rf "${home:?}/previous.new"
    if mv "$old" "$home/previous.new" 2>/dev/null; then rm -rf "${home:?}/previous.app"; mv "$home/previous.new" "$home/previous.app"; else rm -rf "${old:?}" "${home:?}/previous.new"; fi
  fi
  # Cohere Nano is used for accurate final phrases. Live captions still use Parakeet.
  model "$models" cohere-transcribe-2.0-nano-Q8_0.gguf cohere-transcribe-2.0-nano-gguf e964315c3683c5c767418452ccce0819f455ac11 2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89
}

uninstall() {
  quit
  # Otherwise Flick stays in the lists in System Settings with nothing behind it. While the app is still there: macOS
  # won't reset an app it can no longer find.
  [[ -n "${FLICK_KEEP_ACCESS:-}" ]] || tccutil reset All "$id" >/dev/null 2>&1 || true
  rm -rf "${app:?}" "${home:?}/previous.app" "${home:?}/src" "${home:?}/tools" "${home:?}/installed" "${data:?}/models" "${data:?}/codex"
  say "Flick is removed. Your settings and memory are still in $data."
}

from_source() {
  if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install >/dev/null 2>&1 || true
    die "Building needs Apple’s Command Line Tools. Finish the installer that just opened, then run this again."
  fi
  local sdk
  sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null | cut -d. -f1)
  [[ -n "$sdk" ]] && ((sdk >= 26)) || die "Update Apple’s Command Line Tools in System Settings, General, Software Update."
  if [[ -n "${FLICK_SOURCE:-}" ]]; then
    rm -rf "${home:?}/src"; mkdir -p "$home/src"; git -C "$FLICK_SOURCE" ls-files -co --exclude-standard -z | (cd "$FLICK_SOURCE" && xargs -0 tar -cf -) | tar -xf - -C "$home/src"
  elif [[ -d "$home/src/.git" ]]; then
    git -C "$home/src" fetch -q --depth 1 origin main && git -C "$home/src" reset -q --hard FETCH_HEAD
  else
    rm -rf "${home:?}/src"; git clone -q --depth 1 "https://github.com/$repo.git" "$home/src"
  fi
  identity "$home/signing"
  say "Building Flick (a few minutes the first time)"
  # Built beside the installed app, so a failed build never breaks a working one.
  local log="$home/build.log"
  if ! FLICK_DEST="$work/Flick.app" "$home/src/build.sh" >"$log" 2>&1; then
    tail -15 "$log" >&2; die "The build failed. The full log is $log"
  fi
  codesign --verify --deep --strict "$work/Flick.app" || die "The new build did not pass its signature check."
  sum=""; rm -f "$home/installed"
}

# macOS ties your permissions to the signature. A key made once on this Mac, in its own keychain, keeps them when Flick
# is built again. It is trusted by nothing else.
identity() {
  security find-identity -p codesigning 2>/dev/null | grep -q '"Flick Local Signing"' && return 0
  local dir="$1" chain="$1/flick.keychain-db" pass made
  if [[ ! -f "$chain" ]]; then
    mkdir -p "$dir"; chmod 700 "$dir"; made=$(mktemp -d)
    pass=$(/usr/bin/openssl rand -hex 24); (umask 077; echo "$pass" >"$dir/password")
    printf '[req]\ndistinguished_name=d\nx509_extensions=v\nprompt=no\n[d]\nCN=Flick Local Signing\n[v]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nbasicConstraints=critical,CA:false\n' >"$made/c"
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$made/c" -keyout "$made/k" -out "$made/p" >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -inkey "$made/k" -in "$made/p" -out "$made/i.p12" -passout "pass:$pass" >/dev/null 2>&1
    security create-keychain -p "$pass" "$chain"
    security set-keychain-settings "$chain"
    security import "$made/i.p12" -k "$chain" -P "$pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$chain" >/dev/null 2>&1
    rm -rf "${made:?}"
  fi
  security unlock-keychain -p "$(cat "$dir/password")" "$chain"
  export FLICK_KEYCHAIN="$chain"
}

# All of it has arrived before any of it runs.
main "$@"

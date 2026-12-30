#!/bin/bash
# Install or update Flick from source.
#
#   curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash
#
# It is built on your Mac, so there is no downloaded app for macOS to block. You still
# approve Accessibility and the microphone yourself, inside Flick. Nothing needs sudo.
#
# Options (after "bash -s --"):
#   --small-speech   only the 110M speech model (130 MB instead of 860 MB)
#   --no-open        build without opening Flick
#   --uninstall      remove Flick, its source and its speech models
set -euo pipefail

main() {
  local small=0 open=1 remove=0
  for option in "$@"; do
    case "$option" in
      --small-speech) small=1 ;;
      --no-open) open=0 ;;
      --uninstall) remove=1 ;;
      *) die "Unknown option: $option" ;;
    esac
  done

  local home="${FLICK_HOME:-$HOME/.flick}" app="${FLICK_DEST:-$HOME/Applications/Flick.app}"
  local data="$HOME/Library/Application Support/Flick"
  local models="${FLICK_MODELS:-$data/models}"

  if ((remove)); then
    pkill -f "^$app/Contents/MacOS/Flick" >/dev/null 2>&1 || true
    rm -rf "$app" "$home/src" "$home/tools" "$home/signing" "$models"
    say "Removed Flick. Your memory and settings are still in $data."
    return
  fi

  [[ "$(uname -sm)" == "Darwin arm64" ]] || die "Flick needs a Mac with Apple silicon."
  (( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || die "Flick needs macOS 26 or newer."
  if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install >/dev/null 2>&1 || true
    die "Apple's Command Line Tools are needed. Finish the installer that just opened, then run this again."
  fi
  local sdk; sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null | cut -d. -f1)
  [[ -n "$sdk" ]] && ((sdk >= 26)) || die "Update Apple's Command Line Tools in System Settings, General, Software Update."

  mkdir -p "$home" "$models"
  say "Getting Flick"
  if [[ -n "${FLICK_SOURCE:-}" ]]; then
    rm -rf "$home/src"; mkdir -p "$home/src"; git -C "$FLICK_SOURCE" ls-files -co --exclude-standard -z | (cd "$FLICK_SOURCE" && xargs -0 tar -cf -) | tar -xf - -C "$home/src"
  elif [[ -d "$home/src/.git" ]]; then
    git -C "$home/src" fetch -q --depth 1 origin main && git -C "$home/src" reset -q --hard FETCH_HEAD
  else
    rm -rf "$home/src"; git clone -q --depth 1 https://github.com/SrihariPHS/Flick.git "$home/src"
  fi

  if ! command -v cmake >/dev/null; then
    say "Getting the build tool"
    [[ -x "$home/tools/bin/cmake" ]] || { /usr/bin/python3 -m venv "$home/tools" && "$home/tools/bin/pip" install -q --disable-pip-version-check 'cmake==4.1.2'; }
    export PATH="$home/tools/bin:$PATH"
  fi

  say "Getting the speech models (kept on this Mac)"
  if ((small)); then speech_models "$models" small; else speech_models "$models" full; fi

  identity "$home/signing"

  say "Building (a few minutes the first time)"
  # Build beside the installed app, so a failed build never breaks a working one.
  local fresh="$home/build/Flick.app" log="$home/build.log"
  rm -rf "$home/build"; mkdir -p "$home/build"
  if ! (cd "$home/src" && FLICK_DEST="$fresh" ./setup.sh) >"$log" 2>&1; then
    tail -15 "$log" >&2; die "The build failed. The full log is $log"
  fi
  codesign --verify --deep --strict "$fresh" || die "The new build did not pass its signature check."

  pkill -f "^$app/Contents/MacOS/Flick" >/dev/null 2>&1 || true
  mkdir -p "$(dirname "$app")"
  rm -rf "$home/previous.app"; [[ -d "$app" ]] && mv "$app" "$home/previous.app"
  mv "$fresh" "$app"; rm -rf "$home/build"

  say "Flick is in $app"
  command -v codex >/dev/null || say "Next: install the Codex command-line tool and sign in. Flick uses it to think."
  ((open)) && open "$app"
  return 0
}

say() { printf '\033[1m›\033[0m %s\n' "$*"; }
die() { printf 'Flick: %s\n' "$*" >&2; exit 1; }

speech_models() {
  local models="$1" mode="$2"
  mkdir -p "$models"
  model "$models" silero-vad-v6.2-F32.gguf silero-vad-v6.2-gguf a9b2d61c20ae4ddf3644edb34969e8185a485448 0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6
  if [[ "$mode" != detector ]]; then
    model "$models" parakeet-tdt_ctc-110m-Q8_0.gguf parakeet-tdt_ctc-110m-gguf 1c3f0d5378fdd358905cc410a93ed9e64f52d170 7dd44c74a331d788a4e5f8b16913b3feb29ced22cf5613aad0e0f6cd30516296
  fi
  if [[ "$mode" == full ]]; then
    model "$models" parakeet-unified-en-0.6b-Q8_0.gguf parakeet-unified-en-0.6b-gguf 843b1b175ace04f5a89d379c79e2518c0d065b25 4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795
  fi
  # Cohere Nano is used for accurate final phrases. Live captions still use Parakeet.
  model "$models" cohere-transcribe-2.0-nano-Q8_0.gguf cohere-transcribe-2.0-nano-gguf e964315c3683c5c767418452ccce0819f455ac11 2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89
}

# Fetch one model at a fixed revision and check it before it is used.
model() {
  local file="$1/$2" url="https://huggingface.co/handy-computer/$3/resolve/$4/$2" sum="$5" have
  if [[ ! -f "$file" ]]; then
    # Handy keeps the same files. Reuse them instead of downloading again.
    for have in "$HOME/.cache/huggingface/hub/models--handy-computer--$3/snapshots"/*/"$2" "/Applications/Handy.app/Contents/Resources/resources/models/$2"; do
      [[ -f "$have" ]] && { cp -c -L "$have" "$file.part.$$" 2>/dev/null || cp -L "$have" "$file.part.$$"; break; }
    done
    [[ -f "$file.part.$$" ]] && echo "$sum  $file.part.$$" | shasum -a 256 -c - >/dev/null 2>&1 || curl -q -fsSL --connect-timeout 10 --max-time 300 --retry 2 -o "$file.part.$$" "$url" || { rm -f "$file.part.$$"; die "Could not download $2."; }
    echo "$sum  $file.part.$$" | shasum -a 256 -c - >/dev/null 2>&1 || { rm -f "$file.part.$$"; die "$2 did not match its checksum, so it was not used."; }
    mv "$file.part.$$" "$file"
  fi
}

# macOS ties your approvals to the signature. A certificate made once on this Mac, in its
# own keychain, keeps them when Flick is rebuilt. It is trusted by nothing else.
identity() {
  security find-identity -p codesigning 2>/dev/null | grep -q '"Flick Local Signing"' && return 0
  local dir="$1" chain="$1/flick.keychain-db" pass work
  if [[ ! -f "$chain" ]]; then
    mkdir -p "$dir"; chmod 700 "$dir"; work=$(mktemp -d)
    pass=$(/usr/bin/openssl rand -hex 24); (umask 077; echo "$pass" >"$dir/password")
    printf '[req]\ndistinguished_name=d\nx509_extensions=v\nprompt=no\n[d]\nCN=Flick Local Signing\n[v]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nbasicConstraints=critical,CA:false\n' >"$work/c"
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/c" -keyout "$work/k" -out "$work/p" >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -inkey "$work/k" -in "$work/p" -out "$work/i.p12" -passout "pass:$pass" >/dev/null 2>&1
    security create-keychain -p "$pass" "$chain"
    security set-keychain-settings "$chain"
    security import "$work/i.p12" -k "$chain" -P "$pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$chain" >/dev/null 2>&1
    rm -rf "$work"
  fi
  security unlock-keychain -p "$(cat "$dir/password")" "$chain"
  export FLICK_KEYCHAIN="$chain"
}

# The signed app can restore missing speech assets without reinstalling itself.
if [[ "${1:-}" == --repair-speech ]]; then
  [[ "$#" == 3 && ( "$3" == small || "$3" == detector ) ]] || exit 2
  speech_models "$2" "$3"
else
  main "$@"
fi

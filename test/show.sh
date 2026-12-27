#!/bin/zsh
# A whole request in the real pill, with the real bridge and model, on made-up files or a made-up broken Mac.
#   [FLICK_CLAUDE=haiku] [SHOW_KEEP=dir] test/show.sh "my downloads are a mess, sort them into folders" [undo] [no]
#   SHOW_MAC='{"mute":true}' test/show.sh "theres no sound coming out of my computer"
set -eu
cd "${0:A:h:h}"
source runtime/flags.sh
work=${SHOW_KEEP:-$(mktemp -d)}; mkdir -p "$work/data" "$work/app"
if [[ ! -x "$work/ShowTest" ]]; then
  sources=()
  for f in *.swift; do
    [[ $f == (Foreground|Hands|Icon|Mend).swift ]] && continue
    sed "/^@main struct FlickApp/,\$d;s|UserDefaults.standard|UserDefaults(suiteName:\"FlickShow\")!|;s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:\"$work/app\")|;s|home+\"/Library/Application Support/Flick\"|\"$work/app\"|;s|Bundle.main.path(forResource:\"bridge\",ofType:\"py\")!|\"$work/bridge.py\"|;s|p.environment?\[\"PYTHONDONTWRITEBYTECODE\"\]=\"1\"|for k in [\"FLICK_DATA\",\"FLICK_HOME_FOLDER\"] {p.environment?[k]=ProcessInfo.processInfo.environment[k]}|;s|\"PYTHONDONTWRITEBYTECODE\":\"1\"\]|\"FLICK_DATA\":\"$work/data\",\"FLICK_HOME_FOLDER\":\"$work/home\"]|" "$f" > "$work/app/$f"; sources+=("$work/app/$f")
  done
  target=(-swift-version 5 -target arm64-apple-macos26.0)
  swiftc -O $target engine/main.swift -o "$work/cu" 2>/dev/null &
  swiftc -O $target Foreground.swift -o "$work/Foreground" 2>/dev/null &
  swiftc -O $target Mend.swift -o "$work/Mend" 2>/dev/null &
  swiftc -O -parse-as-library $target Hands.swift -o "$work/Hands" 2>/dev/null &
  swiftc -j 3 $target $sources test/ShowTest.swift ThirdParty/Freefall/*.swift "${flags[@]}" -o "$work/ShowTest" 2> >(grep -E 'error' >&2)
  wait
fi
cp *.py test/fake_mac.py "$work/"; rm -rf "$work/home" "$work/data"; mkdir -p "$work/data"
python3 - "$work" <<'P'
import os,sys;from pathlib import Path
sys.path.insert(0,'test');work=Path(sys.argv[1])
import live_tools,live_desktop
live_tools.fill(work/'home')
if os.environ.get('SHOW_MAC'):
    (work/'mac').write_text(os.environ['SHOW_MAC']);(work/'mend.py').open('a').write(live_desktop.MAC)
P
export FLICK_DATA="$work/data" FLICK_HOME_FOLDER="$work/home" FLICK_NOTCH_SOCKET="$work/s"
code=0; "$work/ShowTest" "$@" || code=$?
[[ -n ${SHOW_KEEP:-} ]] || rm -rf "$work"; exit $code

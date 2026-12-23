#!/bin/bash
# Download the tested multi-call preview, build locally, and keep the prior app.
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"
revision=dd8e0e91eba6bb531fbddf59908a381021476d44
app="$HOME/Applications/Flick.app"
base="$HOME/.flick"
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "Flick requires an Apple silicon Mac."; exit 1; }
xcode-select -p >/dev/null 2>&1 || { echo "Install Apple's Command Line Tools with xcode-select --install and run this again."; exit 1; }
if ! sw_vers -productVersion | awk -F. ' {exit !($1>27 || ($1==27 && $2>=2))}'; then
  echo "This preview requires macOS 27.2 or later."; exit 1
fi
mkdir -p "$base" "$HOME/Applications" "$base/backups"
work=$(mktemp -d "$base/preview.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
echo "Downloading Flick from GitHub…"
git init -q "$work/source"
git -C "$work/source" fetch -q --depth=1 https://github.com/SrihariPHS/Flick.git "$revision"
git -C "$work/source" checkout -q --detach FETCH_HEAD
[[ $(git -C "$work/source" rev-parse HEAD) == "$revision" ]]
fresh="$work/Flick.app"
if [[ -x "$base/tools/bin/cmake" ]]; then export PATH="$base/tools/bin:$PATH"; fi
mkdir -p "$work/home" "$base/signing"
ln -s "$base/signing" "$work/home/signing"
FLICK_SOURCE="$work/source" FLICK_HOME="$work/home" FLICK_DEST="$fresh" bash "$work/source/install.sh" --no-open
codesign --verify --deep --strict "$fresh"
echo "Restarting Flick…"
/usr/bin/swift - "$app" <<'SWIFT'
import AppKit
let url=URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
for app in NSRunningApplication.runningApplications(withBundleIdentifier:"local.srihari.Flick") where app.bundleURL?.standardizedFileURL == url {
    guard app.terminate() else {exit(1)}
    let until=Date().addingTimeInterval(10)
    while !app.isTerminated && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.1))}
    if !app.isTerminated {print("Quit Flick, then try again.");exit(1)}
}
SWIFT
backup="$base/backups/Flick-$(date +%Y%m%d-%H%M%S)-$$.app"
if [[ -e "$app" ]]; then mv "$app" "$backup"; echo "Previous version saved in $backup"; fi
if ! mv "$fresh" "$app" || ! if [[ ${FLICK_QUIET:-} == 1 ]]; then open -g "$app"; else open "$app" --args --compose; fi; then
  if [[ -d "$backup" && ! -e "$app" ]]; then mv "$backup" "$app"; fi
  echo "Could not install or open Flick. Check $base/backups."; exit 1
fi
echo "Installed Flick in $app"

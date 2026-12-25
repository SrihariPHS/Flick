#!/bin/zsh
# Whether the app compiles, without building it.
set -eu; cd "${0:A:h:h}"; source runtime/flags.sh
files=($(grep -o 'Flick.swift Assist.swift.*Freefall/\*.swift' build.sh | head -1)); [[ -n $files ]] || files=(Flick.swift $(grep -oE '[A-Z][A-Za-z]+\.swift' build.sh | sort -u | grep -vE '^(Flick|Foreground|Mend|Hands)\.swift$') ThirdParty/Freefall/*.swift)
out=$(swiftc -typecheck -swift-version 5 -target arm64-apple-macos26.0 ${~files} ${${flags:#*.a}} 2>&1) || { print -r -- "$out" | grep -E "error:" || print -r -- "$out"; exit 1; }
echo "compiles"

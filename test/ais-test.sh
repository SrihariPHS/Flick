#!/bin/zsh
# Own model server, OpenCode and Codex's questions, against make-believe AIs, with the agent built here. No screen, mouse or sign-in.
set -eu; cd "${0:A:h:h}"
work=$(mktemp -d) target=(-swift-version 5 -target arm64-apple-macos26.0)
swiftc -O $target agent/*.swift -o "$work/flick-agent" & one=$!
swiftc -O -whole-module-optimization $target engine/cu3/*.swift -o "$work/cu3" & two=$!
wait $one; wait $two
cp *.py "$work/"; (cd "$work"; FLICK_DATA=$work/none python3 kit_host.py menu >menu.txt)
bad=0
python3 test/local_test.py "$work/flick-agent" "$work/s" || bad=1
python3 test/opencode_test.py "$work/flick-agent" "$work/t" || bad=1
pkill -f "$work/cu3" || true; rm -rf "$work"; exit $bad

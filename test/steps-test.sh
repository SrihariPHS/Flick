#!/bin/zsh
# The engine's real steps on a made-up page: no app, no accessibility calls and no input.
set -eu
setopt extendedglob
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# If a substitution stops matching, the test's own function of that name fails to compile.
sed -e 's/^    private func read(/    private func liveRead(/' -e 's/^    private func followNewWindow() {/    private func followNewWindow() {}\
    private func liveFollow() {/' -e 's/^func waitQuiet(/func liveWaitQuiet(/' engine/cu3/Act.swift > "$work/Act.swift"
sed -e 's/^func syncEvents(/func liveSyncEvents(/' -e 's/^func post(/func livePost(/' -e 's/^func postKey(/func livePostKey(/' -e 's/^func beforeMenu(/func liveBeforeMenu(/' \
    -e 's/^func clickAt(/func liveClickAt(/' -e 's/^func pressKey(/func livePressKey(/' \
    -e 's/^func typeKeys(/func liveTypeKeys(/' -e 's/^func typeText(/func liveTypeText(/' engine/cu3/Input.swift > "$work/Input.swift"
sed 's/^private func assignIds(/func assignIds(/' engine/cu3/Snapshot.swift > "$work/Snapshot.swift"
sed 's/^func hasQuit(/func liveHasQuit(/' engine/cu3/Support.swift > "$work/Support.swift"
cat test/StepsTest.swift >> "$work/Act.swift"
swiftc -swift-version 5 -whole-module-optimization -parse-as-library \
    engine/cu3/*.swift~engine/cu3/(main|Act|Input|Snapshot|Support).swift "$work"/{Act,Input,Snapshot,Support}.swift -o "$work/check"
"$work/check"

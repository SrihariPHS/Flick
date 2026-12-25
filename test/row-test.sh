#!/bin/zsh
# Several Flicks in a row: adding, switching, closing. Needs no screen, mouse or microphone.
#   test/row-test.sh [DIR]    with DIR, also pictures of each movement in both themes
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
# No microphone either: asking for one is where a call would begin to listen.
voice_edit='s/AVCaptureDevice.requestAccess(for:.audio){ok in/({(done:@escaping(Bool)->Void) in}){ok in/'
offline=1 app_test row test/RowPreview.swift "$work/Row" 2> >(grep -v 'was built for newer' >&2)
status_=0
"$work/Row" "$@" || status_=$?
# Added, closed and switched at any moment, at each edge of the screen: nothing may touch the window's own edge.
"$work/Row" stress 1 2 3 || status_=$?
if [[ -n ${1:-} ]]; then "$work/Row" "$1" dark || status_=$?; fi
defaults delete "$FLICK_TEST_SUITE" 2>/dev/null || true
rm -rf "$work"
exit $status_

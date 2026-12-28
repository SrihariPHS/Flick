#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
offline=1 app_test quiet-view test/QuietViewTest.swift "$work/QuietView"
QUIET_SHOTS=${QUIET_SHOTS:-} "$work/QuietView"
rm -rf "$work"

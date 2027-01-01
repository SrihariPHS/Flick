#!/bin/zsh
# Every Settings page fits its window, with every AI and model. Needs no permission and touches nothing of yours.
set -eu; cd "${0:A:h:h}"; source test/app.sh
work=$(mktemp -d); offline=1
app_test settings-test test/SettingsTest.swift "$work/SettingsTest"
"$work/SettingsTest" "$@"

#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
app_test agent test/AgentTest.swift "$work/AgentTest"
echo "Test executable: FLICK_TEST_WORK=$work FLICK_TEST_SUITE=$FLICK_TEST_SUITE $work/AgentTest"
swiftc Foreground.swift -o "$work/Foreground"
cp *.py "$work/"
"$work/AgentTest" "$@"

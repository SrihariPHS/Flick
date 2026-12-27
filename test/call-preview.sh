#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
voice_edit='s/Bundle.main.bundleIdentifier=="local.srihari.Flick"/true/;s/p.arguments=\["-r",String(wordsPerMinute)\]/p.arguments=["-r",String(wordsPerMinute),"-o","\/tmp\/flick-reply.aiff"]/'
app_test call-preview test/CallPreview.swift "$work/AgentTest"
echo "Test executable: FLICK_TEST_WORK=$work FLICK_TEST_SUITE=$FLICK_TEST_SUITE $work/AgentTest"
"$work/AgentTest" "$@"

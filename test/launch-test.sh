#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source test/app.sh
work=$(mktemp -d)
offline=1 app_test launch-corpus test/LaunchCorpus.swift "$work/LaunchCorpus"
"$work/LaunchCorpus"

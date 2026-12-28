#!/bin/zsh -l
# Any requests, one per line, for real on this Mac with Codex, to look at: what Flick does and how long each part takes.
# Sending, paying, ordering and deleting are refused.   echo "open my downloads" | FOCUS=Finder test/try.sh
export CODEX_HOME=${CODEX_HOME:-~/.codex} FLICK_MODEL=${FLICK_MODEL:-gpt-6.1-terra} FLICK_TIER=priority FLICK_REMOTE_APP=${ENGINE:-$HOME/Applications/Flick.app} TIMES=1 FLICK_TRACE=/tmp/flick-try.jsonl
cd ${0:A:h:h};rm -f $FLICK_TRACE
while IFS= read -r q; do echo "### $q"; perl -e 'alarm shift; exec @ARGV' ${MOST:-60} python3 test/live_shop.py try "$q" </dev/null 2>&1 | grep --line-buffered -v "shop:" | cut -c1-${WIDE:-330}; done

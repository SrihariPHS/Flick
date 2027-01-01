#!/bin/zsh
# Every Python check, side by side. Prints only what failed, then a count.
cd "${0:A:h:h}"; out=$(mktemp -d); python=${PYTHON:-python3}
checks=(test/*_test.py); checks=(${checks:#test/(local|opencode)_test.py}) # those two are in ais-test.sh
for f in $checks; do
  ( $python -W ignore -m unittest discover -s test -p ${f:t} >$out/${f:t} 2>&1 && : >$out/${f:t}.ok ) &
done; wait
bad=0; for f in $checks; do [[ -f $out/${f:t}.ok ]] || { bad=1; print "FAIL ${f:t}"; tail -${LINES_SHOWN:-25} $out/${f:t}; }; done
print "$(cat $out/*_test.py | awk '/^Ran /{n+=$2}END{print n}') checks, $(ls $out/*.ok 2>/dev/null | wc -l | tr -d ' ') of $#checks files passed"; rm -rf $out; exit $bad

#!/bin/zsh
# Every Python check, side by side. Prints only what failed, then a count.
cd "${0:A:h:h}"; out=$(mktemp -d); python=${PYTHON:-python3}
# The slow file goes in four parts, so that it takes no longer than the rest.
names=($(awk '/^class /{split($2,c,"(");n=c[1]} /^    def test_/{split($2,t,"(");print "lane_test." n "." t[1]}' test/lane_test.py))
for i in 1 2 3 4; do
  part=(); for ((k=i;k<=$#names;k+=4)); do part+=($names[k]); done
  ( cd test; $python -W ignore -m unittest $part >$out/lane$i 2>&1 && : >$out/lane$i.ok ) &
done
for f in test/*_test.py; do
  [[ ${f:t} == lane_test.py ]] && continue
  ( $python -W ignore -m unittest discover -s test -p ${f:t} >$out/${f:t} 2>&1 && ! grep -q '^Ran 0 tests' $out/${f:t} && : >$out/${f:t}.ok ) &
done; wait
cat $out/lane[1-4] >$out/lane_test.py; [[ -f $out/lane1.ok && -f $out/lane2.ok && -f $out/lane3.ok && -f $out/lane4.ok ]] && : >$out/lane_test.py.ok; rm -f $out/lane[1-4].ok
# Thirty files at once can starve one of them. What failed gets one more go by itself, and that it needed it is said.
for f in test/*_test.py; do [[ -f $out/${f:t}.ok ]] && continue
  $python -W ignore -m unittest discover -s test -p ${f:t} >$out/again 2>&1 && ! grep -q '^Ran 0 tests' $out/again && { : >$out/${f:t}.ok; print "${f:t} passed only on its own: $(grep -m1 '^FAIL:\|^ERROR:' $out/${f:t})"; }
done; rm -f $out/again
bad=0; for f in test/*_test.py; do [[ -f $out/${f:t}.ok ]] || { bad=1; print "FAIL ${f:t}"; tail -${LINES_SHOWN:-25} $out/${f:t}; }; done
print "$(cat $out/*_test.py | awk '/^Ran /{n+=$2}END{print n}') checks, $(ls $out/*.ok 2>/dev/null | wc -l | tr -d ' ') of $(ls test/*_test.py | wc -l | tr -d ' ') files passed"; rm -rf $out; exit $bad

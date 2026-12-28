#!/bin/zsh
# Layer 2, everything, RUNS times each (default 10). Results: C:\te\out\L2 then $TE_LAB/out/L2.
cd ${0:A:h}
five="note+form+calc+files+form2"
specs=()
for j in note form files; do specs+=("A: $j" "A seen: $j" "B: $j" "B opens: $j"); done
for set in "note+form" $five; do specs+=("A: $set" "A seen: $set" "B: $set" "B opens: $set"); done
specs+=("A: $five front=2" "B: $five front=2")
specs+=("A opens: s1+s2 front=2" "B opens: s1+s2" "A opens: s1+s2+s3+s4+s5 front=5" "B opens: s1+s2+s3+s4+s5")
python3 te.py go ${NAME:-L2} layer2.py ${1:-10} $specs

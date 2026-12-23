#!/bin/zsh
# Builds `sizes`, which measures folders several times faster than Python can. It is written in Blood, a very young
# language, so its compiler is pinned, stays inside runtime/build, and nothing depends on the result: without it,
# files.py measures the slow way.
set -eu
cd "${0:A:h}"
release=0.0.19 sum=7cbb55dae59d7224e2d1fb1c6a204a4d360105c258f7a8a0e463637ced922128
place=runtime/build/blood stamp="$release $(cat sizes/*.blood | shasum -a 256 | cut -c1-20)"
[[ -x $place/sizes && -f $place/stamp && $(<$place/stamp) == $stamp ]] && exit 0
mkdir -p $place
packed=$place/blood.tar.gz
if [[ ! -x $place/$release/blood ]]; then
  if ! echo "$sum  $packed" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl --retry 3 -fsSL "https://github.com/anomalyco/blood/releases/download/v$release/blood-$release-macos-arm64.tar.gz" -o "$packed"
    echo "$sum  $packed" | shasum -a 256 -c -
  fi
  mkdir -p $place/$release.part && tar -xzf "$packed" -C $place/$release.part && mv $place/$release.part $place/$release && rm "$packed"
fi
# Its own home and store, so it never touches a Blood that is already on this Mac.
export BLOOD_HOME=$PWD/$place/home
blood=$PWD/$place/$release/blood
rsync -a --delete --exclude .blood sizes/ $place/work/
(cd $place/work && "$blood" test && "$blood" build -o ../sizes)
echo $stamp > $place/stamp

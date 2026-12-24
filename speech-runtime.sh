#!/bin/zsh
# Builds the pinned speech library once. Uses its own copy of cmake when this Mac has none.
set -eu
cd "${0:A:h}"
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "Flick is built on Apple silicon Macs."; exit 1; }
[[ -f runtime/build/src/libtranscribe.a ]] && exit 0
if [[ ! -d runtime/transcribe-cpp-sys-0.4.2 ]]; then
  archive=$(mktemp)
  curl -fLsS --retry 3 https://static.crates.io/crates/transcribe-cpp-sys/transcribe-cpp-sys-0.4.2.crate -o "$archive"
  echo "32f94fb1e9a3033101bbd500d02993cfc95e315f24417038fd42f1fd80e1059a  $archive" | shasum -a 256 -c -
  tar -xzf "$archive" -C runtime; rm -f "$archive"
fi
if ! command -v cmake >/dev/null; then
  if [[ ! -x runtime/build/tools/bin/cmake ]]; then
    /usr/bin/python3 -m venv runtime/build/tools
    runtime/build/tools/bin/pip install -q --disable-pip-version-check 'cmake==4.1.2'
  fi
  export PATH="$PWD/runtime/build/tools/bin:$PATH"
fi
bash runtime/compile.sh

#!/bin/zsh
# Builds the pinned speech library once. Uses its own copy of cmake when this Mac has none.
set -eu
cd "${0:A:h}"
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "Flick is built on Apple silicon Macs."; exit 1; }
[[ -f runtime/build/src/libtranscribe.a && -d runtime/transcribe-cpp-sys-0.6.0 ]] && exit 0
if [[ ! -d runtime/transcribe-cpp-sys-0.6.0 ]]; then
  archive=$(mktemp)
  curl -fLsS --retry 3 https://static.crates.io/crates/transcribe-cpp-sys/transcribe-cpp-sys-0.6.0.crate -o "$archive"
  echo "7f20aca77f01e07a7080ee850286b03518e65514b7478348287d2c7a7c69473e  $archive" | shasum -a 256 -c -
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

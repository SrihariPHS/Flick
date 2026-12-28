#!/bin/zsh
# Both engines for Windows on ARM, built on this Mac with the test lab's toolchain (read only). Leaves flick.exe and
# cu.exe in $TE_LAB/share.  build.sh [flick|cu] ; CU_SRC=<cu-core checkout> picks another cu-core.
set -eu
here=${0:A:h}; lab=${TE_LAB:-"/Volumes/1tb Drive SSD/test-engines-lab"}; tools=${TOOLS:-"/Volumes/1tb Drive SSD/Windows Test Lab/tools"}
triple=aarch64-pc-windows-gnullvm
export RUSTUP_HOME="$tools/rustup" CARGO_HOME="$lab/cargo"
export PATH="$tools/cargo/bin:$(echo "$tools"/llvm-mingw-*/bin):$PATH"
export CARGO_TARGET_AARCH64_PC_WINDOWS_GNULLVM_LINKER=aarch64-w64-mingw32-clang
export FLICK_WINDRES=$(command -v aarch64-w64-mingw32-windres)
mkdir -p "$lab/share"
what=${1:-all}
if [[ $what != cu ]]; then
  built=$(cd "$here/../Windows" && CARGO_TARGET_DIR="$lab/target/flick" cargo test --release --target $triple --no-run --message-format=json 2>/dev/null |
    /usr/bin/python3 -I -c 'import sys,json; print([m["executable"] for m in map(json.loads,sys.stdin) if m.get("executable")][-1])')
  cp "$built" "$lab/share/flick.exe"
fi
if [[ $what != flick ]]; then
  src=${CU_SRC:-"$lab/cu-core"}
  (cd "$src/cross" && CARGO_TARGET_DIR="$lab/target/cu" cargo build --release --target $triple 2>&1 | tail -3)
  cp "$lab/target/cu/$triple/release/cu.exe" "$lab/share/cu.exe"
  git -C "$src" rev-parse --short HEAD > "$lab/share/cu.commit"
fi
shasum -a 256 "$lab/share/"{flick,cu}.exe 2>/dev/null

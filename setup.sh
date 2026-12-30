#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "Flick currently targets Apple silicon Macs."; exit 1; }
for tool in cmake swiftc; do command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }; done
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -fLsS --retry 3 https://static.crates.io/crates/transcribe-cpp-sys/transcribe-cpp-sys-0.6.0.crate -o "$archive"
echo "7f20aca77f01e07a7080ee850286b03518e65514b7478348287d2c7a7c69473e  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C runtime
bash runtime/compile.sh
./build.sh

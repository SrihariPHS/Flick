#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "Flick currently targets Apple silicon Macs."; exit 1; }
for tool in cmake swiftc python3; do command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }; done
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -fLsS --retry 3 https://static.crates.io/crates/transcribe-cpp-sys/transcribe-cpp-sys-0.4.2.crate -o "$archive"
echo "32f94fb1e9a3033101bbd500d02993cfc95e315f24417038fd42f1fd80e1059a  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C runtime
bash runtime/compile.sh
./build.sh

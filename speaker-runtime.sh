#!/bin/zsh
# Optional local speaker matching. Pinned Apple Silicon runtime and model.
set -eu
cd "${0:A:h}"
root=runtime/build/speaker
mkdir -p "$root"
cd "$root"
fetch() {
  if ! echo "$2  $1" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl --retry 2 -fsSL "$3" -o "$1.tmp"
    echo "$2  $1.tmp" | shasum -a 256 -c -
    mv "$1.tmp" "$1"
  fi
}
fetch core.whl e5ee190b0ec1ffb00b8bacb1b4b3aed1ad6ae4d4d16b9a4f245244cfe9c18e4a https://files.pythonhosted.org/packages/23/9b/28d6b76762ced68a3f90328b14117edece2e833f276526b4ef24a1d1197e/sherpa_onnx_core-2.0.4-py3-none-macosx_11_0_arm64.whl
fetch speaker.onnx 98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5 https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx
unzip -jo core.whl '*/lib/libonnxruntime.dylib' '*/lib/libsherpa-onnx-c-api.dylib'

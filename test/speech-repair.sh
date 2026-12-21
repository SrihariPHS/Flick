#!/bin/bash
# Exercise the bundled repair entry point offline with an isolated Handy cache.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" PATH="$work:$PATH"
models="$work/Flick models"
name=parakeet-tdt_ctc-110m
cache="$HOME/.cache/huggingface/hub/models--handy-computer--$name-gguf/snapshots/test"
mkdir -p "$cache" "$models"
touch "$models/silero-vad-v6.2-F32.gguf"
printf 'invalid model' > "$cache/$name-Q8_0.gguf"
cat > "$work/curl" <<'MOCK'
#!/bin/bash
touch "$HOME/download"
while [[ $1 != -o ]]; do shift; done
printf 'truncated download' > "$2"
MOCK
chmod +x "$work/curl"
bash install.sh --repair-speech "$models" detector
[[ ! -e "$HOME/download" ]]
if bash install.sh --repair-speech "$models" small; then exit 1; fi
[[ -e "$HOME/download" ]]
[[ -z "$(find "$models" -name 'parakeet*')" ]]

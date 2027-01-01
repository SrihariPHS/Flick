#!/bin/bash
# The same as the line in the README, for double-clicking in a copy of this repository.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "$here/install.sh" ]]; then exec bash "$here/install.sh" "$@"; fi
curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash -s -- "$@"

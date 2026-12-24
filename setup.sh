#!/bin/bash
# build.sh fetches and builds what it needs by itself. Kept for the name people know.
set -euo pipefail
exec "$(cd "$(dirname "$0")" && pwd)/build.sh"

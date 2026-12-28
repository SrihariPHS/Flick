#!/usr/bin/env bash
set -eu
ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/flick-linux"
BIN="${XDG_BIN_HOME:-$HOME/.local/bin}"
DESKTOP="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$ROOT" "$BIN" "$DESKTOP"
cp "$(dirname "$0")/flick.py" "$(dirname "$0")/agent.py" "$ROOT/"
chmod +x "$ROOT/flick.py"
cat > "$BIN/flick" <<EOF
#!/usr/bin/env bash
exec /usr/bin/python3 "$ROOT/flick.py" "\$@"
EOF
chmod +x "$BIN/flick"
cat > "$DESKTOP/flick.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Flick
Comment=Fast, direct computer help
Exec=$BIN/flick
Icon=utilities-terminal
Terminal=false
Categories=Utility;Accessibility;
StartupNotify=true
StartupWMClass=flick.py
EOF
printf 'Installed Flick for Linux. Start it with %s\n' "$BIN/flick"
/usr/bin/python3 "$ROOT/flick.py" --check || true

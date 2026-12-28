# Flick for Linux

An app window holding the same pill as Flick on the Mac and Windows, with File, Edit, View, Window and Help along the top. It opens short, grows once there is a talk, and its Settings gear goes quiet five seconds after opening.

Ask in your own words. Flick reads the window you were in through the accessibility tree, acts on it, and reads it again before it says it is done. It asks before pressing Send, Delete, Pay and the like, never types passwords, never runs shell commands, and Escape stops it.

## Install

Needs Claude Code (signed in once), GTK 3 and AT-SPI for Python, xdotool, and ImageMagick (for looking at apps that publish nothing to read):

```sh
sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-atspi-2.0 at-spi2-core xdotool imagemagick   # Debian, Ubuntu
Linux/install.sh
```

`python3 Linux/flick.py --check` says what is missing.

## Limits

- **X11 only so far.** On Wayland, typing into other apps does not work reliably and this has not been tested.
- Apps that publish no accessibility tree (some games and custom-drawn apps) cannot be read. Chromium and Electron apps need `--force-renderer-accessibility`.
- No voice, no drawing on the screen, and no background work yet: those are Mac and Windows only.

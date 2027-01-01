# Flick for Linux

The same pill as Flick on the Mac and Windows, and nothing around it. It is a button on the taskbar: press it, or open Flick again, and the pill comes. The talk opens inside it. The Settings gear goes quiet five seconds after opening; right-click the pill for the rest. Escape stops a task, or puts the pill away.

Ask in your own words. Flick reads the window you were in through the accessibility tree, acts on it, and reads it again before it says it is done. It asks before pressing Send, Delete, Pay and the like, never types passwords, and never runs shell commands.

## Install

Needs Claude Code (signed in once), GTK 3 and AT-SPI for Python, xdotool, and ImageMagick (for looking at apps that publish nothing to read):

```sh
sudo apt install python3-gi python3-gi-cairo gir1.2-gtk-3.0 gir1.2-atspi-2.0 at-spi2-core xdotool imagemagick   # Debian, Ubuntu
Linux/install.sh
```

`python3 Linux/flick.py --check` says what is missing.

## Limits

- **X11 only so far.** On Wayland, typing into other apps does not work reliably and this has not been tested.
- Apps that publish no accessibility tree (some games and custom-drawn apps) cannot be read. Chromium and Electron apps need `--force-renderer-accessibility`.
- No voice, no drawing on the screen, and no background work yet: those are Mac and Windows only.

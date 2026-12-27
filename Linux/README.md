# Flick for Linux

Flick for Linux is a normal app window with the same direct pill treatment as the Mac and Windows versions. It keeps the interaction surface small and uses the tools already present in the desktop session.

## Run

```sh
python3 Linux/flick.py --self-test
python3 Linux/flick.py
```

Install it for the current user with `Linux/install.sh`. Claude Code is optional for the direct `open`, `type`, `press` and window-list commands. General requests use Claude Code when it is installed.

For pointer and keyboard control, install `xdotool` on X11. On Wayland, `wtype` handles typing and the compositor's own tools should be used for pointer control. Flick never runs arbitrary shell text from a model response. It accepts only the small JSON action vocabulary in `flick.py`.

## What is verified

The parser, direct commands and action allow-list run in the repository's Python test suite. Linux runtime visual testing needs a Linux desktop session, so the repository also has a Linux CI job for the headless checks.

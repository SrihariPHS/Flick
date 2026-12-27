Cua Driver 0.87.0, MIT, from https://github.com/trycua/cua (libs/cua-driver), release `cua-driver-rs-v0.87.0`.

Only "Flick Cua" carries it. `zsh build-cua.sh` builds that copy, and `cua-driver.sh` holds the pinned version and checksum.
`cua.py` starts it with telemetry and update checks off.

Known to be weaker than cu-core 3: a slider on a web page doesn't take a new value, a pop-up on a page behind your windows
can be refused, and selecting words or dragging isn't wired up yet.

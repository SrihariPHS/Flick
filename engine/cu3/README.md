cu-core 3.2.1 (`mac/`), from github.com/SrihariPHS/cu-core, branch `main`, commit 6a47196.

Added for Flick:

- `Flick.swift`: what is under the pointer, where a control is on the screen, and the words drawn in one row.
- `_meta.cu.front` (lines marked `Flick`): work the user is watching. It follows the window in front, takes `[x,y]` as points
  of the screen, and stops when another app comes to the front.
- `main.swift` takes its one connection from the app that starts it (`CU_FD`) and listens nowhere. The original listens on a
  socket path, where any program of the same user could have used the permission Flick was given.

`stop_before` is an extra here, never the only guard: `foreground.py` judges every step first.

Also changed for Flick, each marked `Flick` in the source: a short table on a page is read whole, a page that is longer than its window scrolls
from the part that shows, an edited cell on a page keeps the keys between acts, a box that opens on a page is named, and why drawn words could not be read
comes first in the reply.

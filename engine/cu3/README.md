cu-core 3.1 (`mac/`), from github.com/SrihariPHS/cu-core, branch `cu-next`, commit 0d7f1607f7b4c2156d50b90f88c55b62b6f1e56a.

Added for Flick:

- `Flick.swift`: what is under the pointer, where a control is on the screen, and the words drawn in one row.
- `_meta.cu.front` (lines marked `Flick`): work the user is watching. It follows the window in front, takes `[x,y]` as points
  of the screen, and stops when another app comes to the front.
- `main.swift` takes its one connection from the app that starts it (`CU_FD`) and listens nowhere. The original listens on a
  socket path, where any program of the same user could have used the permission Flick was given.

`stop_before` is an extra here, never the only guard: `foreground.py` judges every step first.

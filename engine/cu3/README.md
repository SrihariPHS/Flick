cu-core 3.1 (`mac/`), from github.com/SrihariPHS/cu-core, branch `cu-next`, commit c2a4530c74e69a7900d603cc7d66d3a6dabb0584.

Changes, all marked `Flick:` in the source:

- With `CU_ASK=0` it leaves asking for permissions to Flick (`main.swift`).
- Behind the lock screen it says so at once instead of reading apps that can't answer (`Server.swift`).
- Windows on another desktop are found, as they all are while the user has a full-screen app in front (`Support.swift`, `Vision.swift`).
- Setting a stepper no longer reads every row of a table beside it, or takes two steppers for a date (`Act.swift`).

`stop_before` is an extra here, never the only guard: `foreground.py` judges every step first.

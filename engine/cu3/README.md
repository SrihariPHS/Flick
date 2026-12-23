cu-core 3.1 (`mac/`), from github.com/SrihariPHS/cu-core, branch `cu-next`, commit c2a4530c74e69a7900d603cc7d66d3a6dabb0584.

Two changes, both marked `Flick:` in the source: with `CU_ASK=0` it leaves asking for permissions to Flick (`main.swift`),
and behind the lock screen it says so at once instead of reading apps that can't answer (`Server.swift`).

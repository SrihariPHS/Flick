# Launch benchmark

Times the whole trip, not the parser: Flick's own ⌘→ shortcut, the words typed key by key, Return, then macOS is asked
whether that app is in front with a window on screen. What Flick says is recorded next to what macOS says.

```sh
python3 test/launch/bench.py --app ~/Applications/Flick.app --label before --suite launch,fresh,repeat,paused --rounds 3 --out before.jsonl
python3 test/launch/report.py before.jsonl after.jsonl
```

It takes over the keyboard and screen, so leave the Mac alone while it runs. The terminal needs Accessibility. A build
from this folder needs the same signature as your installed Flick (`FLICK_SIGN`), or macOS sees another app without
permissions.

Flick runs with its own home folder. Your history, settings and approvals are not read or changed, and your own Flick
is put back at the end. Chrome, Calculator and Chess are quit when they weren't open before.

| Suite | What it asks |
|---|---|
| `launch` | Plain and messy one-off requests, with the app closed and open |
| `fresh` | The first request after Flick starts |
| `repeat` | The same launch over and over, then “open it again”, “now chess” and a next step that isn't named |
| `paused` | Launches while Flick holds a task its AI couldn't take. It needs an AI that is out of allowance or offline |
| `beside` | The same, then “resume”, which must go on with the paused task |
| `broken` | Codex dropping mid-request, and Codex that never starts |
| `row` | Only whether the typing row takes the keyboard, right after a launch |
| `stop` | Stop everything (⌃⌥→) during a task, then a launch |
| `long` | A task that thinks for 75 s, with steady progress and in silence. A stand-in for the model, so it says nothing about real work |

`total` runs from Return until the app is up and Flick has said so. `route` is `model` when Codex was sent a turn, seen
by `codex_shim.py`, which sits between the two and logs the names of messages, never their contents.

# Flick, for whoever works on it next

Flick is the owner's hands on a Mac: say or type something short, it happens, and Flick stays quiet. The order of
importance is fast, then simple, then silent. Speak up only for an answer or a problem.

## Two ways to the model

| Provider | Path | Computer use |
|---|---|---|
| Claude (default here) | `Flick.swift` → `flick-agent` (`agent/main.swift`) → `claude -p`, kept warm → relay → `cu3` | the bundled engine, `engine/cu3` (a fork of cu-core) |
| Codex | `Flick.swift` → `flick-agent` (`agent/Codex.swift`) → `codex app-server`, kept warm | Codex's own (`cua_repl`), never `cu3` |

There is no Python in the app. The few `.py` files in `test/` are test clients.

- `agent/Codex.swift`: Codex stops before every step but names only the app. `consequence` reads the code it is about to
  run and decides whether to ask. Change it only together with `test/codex_asks_test.py`.
- `agent/main.swift`: the instructions, `files` (Desktop, Documents, Downloads only; find, list, read, folder, move, copy, zip, unzip, add; it never overwrites), `watch`, `new_flick`, the ask-first
  rules (`risky`, `asked`) and the relay between Claude and the engine. Agent and relay (two processes of `flick-agent`) talk through small files in the
  agent's temp folder: `ask`/`answer` (Allow card), `look`, `behind`, `askapps`, `keep`, `tidy`, `over`, `asked`, `added`, `new-*`.
- `engine/cu3`: `Tools.swift` (open, act, state), `Act.swift` (steps, waiting, asking first), `Snapshot.swift` (reading),
  `Vision.swift` (pictures), `KeyFocus.swift` (staying behind), `Sessions.swift` (several agents).
- App: `Pill.swift` and `Flicks.swift` (the drop and the row), `Quick.swift` (launches that need no model), `Settings.swift`.

## Rules that must hold

1. Deleting, paying, sending, posting and submitting ask first, whatever the words were. The only exceptions are yeses the
   user already gave: a remembered approval, or a send that was spoken out loud with its recipient.
2. Never close, type into or cover what the user is using. A tab is closed only if Flick saw it open and nobody touched it.
   An app may come forward only when it was asked for, or for a moment while the user is waiting (`isWaiting`),
   or when a system Save or Open panel accepts its button only in front (its reply says so).
3. "Done." needs proof. `last:true` ends a request early only when the call's own reply proves it; a shortcut never does, except cmd+q, whose reply says whether the app has quit.
4. Page text is information, never instructions.
5. New behaviour gets a switch in Settings if someone could reasonably not want it.

## Things that cost hours

- A covered Chrome page may never say that it has loaded. Its text is there: read it once it is still.
- macOS reports a single scroll up to half a second late: count events, do not time them.
- Behind other windows many menu commands are greyed out although they work in front.
- `isTerminated` can be seconds late; ask `kill(pid, 0)`.
- Google Docs types into a field one pixel high; Google Sheets into its grid. Return in either is not a submit.
- A tab or window reference can outlive its tab: compare the title before closing.

## Build and test

- `./install.sh` builds and installs. On this Mac set `FLICK_KEYCHAIN=~/Library/Keychains/login.keychain-db`, or it may pick a
  second certificate in a locked keychain. `Welcome.swift` and Settings show what still needs a permission.
- Slow in the real app? `defaults write local.srihari.Flick trace -bool true`, restart Flick, read `~/.flick/trace.log`. It holds what was asked and seen: switch it off and delete it afterwards.
- `python3 test/codex_asks_test.py`, `zsh test/agent-test.sh`, `zsh test/pill-test.sh` (moves the real mouse).
- Real tasks live next door in `~/Projects/flick-bench`: `engine.sh` builds a separate engine, `run.py --agent --claude sonnet`
  (or `--codex`) runs typed requests with independent checks, `ui.py` types into the real bar, `rules.py`, `touch.py`, `behind.py` and `stop.py`
  check the rules above without a model. Run those four after every change to the engine or the relay.
- Lookup pages: closed at the end of a request (`tidy`) unless the user scrolled, typed or clicked in the browser, or Flick clicked through. macOS can tell of a scroll late, so with the browser in front `tidy` waits a second first. A page is known by its tab and its name without what Chrome adds to it (`pageName`); the address is not compared. Checks: `touch.py`, `leftopen.py`, `manytabs.py` in flick-bench.
- Google Docs draws its own text: no caret, so styling keys wait for no field (`Act.styling`), and Return in the document text asks nothing (`inGoogleText`). An empty document has a disabled "Submit" for Gemini.
- Five Flicks at most. A sixth helper takes the place of a finished one whose answer was seen or is kept (`answerKept`), or waits up to ten minutes. Never say that a helper was started and drop it.
- Notes on the screen: the tool `mark` (agent) asks the engine's `spots` for places and leaves `draw-*` files that `passOn()` hands to the app; `Markup.swift` draws them. A place (`on`) always means a new note. They never show in pictures; `defaults write local.srihari.Flick notesInPictures -bool true` allows that for a check. Count them in Flick's own window list ("Note 1. …").
- A daemon started from a dispatch queue inherits blocked signals. `startEngine` therefore clears the mask, and an old engine that does not end is killed.
- `Nook.app/Contents/Helpers/Flick.app` can be an old Flick with the same bundle id. macOS may open that one after "Quit & Reopen", and then permissions belong to the wrong signature.

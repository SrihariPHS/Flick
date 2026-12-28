# Flick on Windows: its own engine (A) or cu-core's cu.exe (B)?

Tested on 28 December 2026. A = Flick `a84a65e` (`windows-app`), driven through `Desk`, the same calls the model makes.
B = cu-core `210c418` (`quiet`, now `main` `a6320b4`, 3.3.0); layer 1 jobs 1 and 2 were run on `ddf6966` and not repeated.
Windows 11 ARM64 (build 26300), Edge 159, 800×600 at 100 %, a private copy of the Flick test VM with no network. No AI model in any job.

## 1. Verdict

**Switch the clicking and typing to cu.exe for work behind the person's window: there Flick's engine typed the person's own
keys into its files and could not fill a web form at all, while cu.exe, with the apps already open, got all 100 jobs right
behind the typing person.** It is not a drop-in: first cu-core needs its failure on acting straight after opening Settings or
Calculator fixed, and its lost keystrokes when it opens five apps at once, and Flick needs its confirmations, guide and notes adapted to it.

In front and alone the two are close, apart from Flick's leftover line in Notepad, its number and date boxes and its long
lists. Its faults that report success are in section 4 and are worth fixing either way.

## 2. Layer 1: the engines alone

10 runs each, taking turns A, B, A, B, from a reset PC with a fresh engine process. Judged by the file, the folder, the page's
own report, or Windows UI Automation asked from a separate process. Times are medians of the engine calls only.
The host was also running a training job and Flick's VM for part of this, so compare A with B, not the seconds themselves.

| Job | A right | B right | A s | B s |
|---|---|---|---|---|
| 1 Notepad: replace all, add a line, save as | **0/10, unreported** | 10/10 | 3.3 | 5.8 |
| 2 Calculator sum, read result | 10/10 | 9/10 | 2.5 | 1.9 |
| 3 Edge web form, each engine's working steps | 10/10 | 10/10 | 2.4 | 2.0 |
| 3x Number box by `set` | 0/10 | 10/10 | 1.5 | 1.1 |
| 3y Date box by `set` | **0/10, unreported** | 10/10 | 1.6 | 1.0 |
| 4 Address, second tab, back, read both | 10/10 | 10/10 | 5.5 | 4.0 |
| 5 Explorer: folder, rename, no overwrite | 10/10 | 10/10 | 4.9 | 5.0 |
| 6 Settings Bluetooth, act right after open | 10/10 | **0/10** | 3.1 | 0.7 |
| 6p the same after a 4 s pause (reference only) | 10/10 | 10/10 | 3.1 | 2.3 |
| 7 Save As: fill, cancel, then save | 10/10 | 10/10 | 3.6 | 5.8 |
| 8a List item 180 of 600 | 10/10 | 10/10 | 2.1 | 1.4 |
| 8b List item 540 of 600 | 0/10 | 10/10 | 2.3 | 1.4 |
| 9a Accents, emoji, quotes, line breaks: Notepad | 10/10 | 10/10 | 2.6 | 4.7 |
| 9b the same: web box | 10/10 | 10/10 | 1.6 | 1.3 |
| 10 Page that redraws and freezes | 10/10 | 10/10 | 3.2 | 3.7 |
| 11 Missing or disabled things (says so) | 10/10 | 10/10 | 3.2 | 3.8 |
| 12a Drag | 10/10 | 10/10 | 3.2 | 1.0 |
| 12b Scroll | 10/10 | 10/10 | 2.3 | 2.1 |
| 12c Right-click menu | 10/10 | 10/10 | 1.8 | 1.1 |
| 12d Double-click | 10/10 | 10/10 | 1.6 | 0.9 |
| Known: Ctrl+L in an unused Edge window | 12/12 | 10/10 | 3.5 | 2.5 |
| Known: Ctrl+N in an unused Edge window | 10/10 | 10/10 | 3.2 | 2.6 |

Failures not marked unreported were reported by the engine.

Where the two needed different steps: the form (Flick takes a number and a date only by click then type; cu.exe by `set`),
`open`'s argument (`path` / `file`), scroll (`dy` 320 against −8: Flick counts points, +down; cu.exe notches, −down), and drag
(Flick takes screen points only; cu.exe takes names). Everything else is identical.

## 3. Layer 2: behind the person's window, and several at once

A stand-in person has their own maximized window and types into it with real key events about 12 times a second.
"Front" was asked of Windows every 2 ms. 10 rounds each.

- **A** = Flick's background mode (`state` and `act` by name only). It **cannot open apps, press keys or type**, so the harness opened everything for it.
- **A seen** = the same, after each task read its window once while it still showed.
- **B** = cu.exe on apps already open. **B opens** = cu.exe opens them too.

| Scenario | All jobs right | Jobs right | Unreported wrong | Another window took the front | Away, median / longest ms | Keys lost / typed | Time s |
|---|---|---|---|---|---|---|---|
| A: note (job 1) | 0/10 | 0/10 | 10 | 10/10 | 2440 / 2855 | 222/431 | 2.6 |
| A seen: note | 0/10 | 0/10 | 10 | 10/10 | 2488 / 2756 | 220/403 | 2.4 |
| B: note | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/1087 | 7.7 |
| B opens: note | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/1280 | 8.8 |
| A: form (job 3, no number or date) | 0/10 | 0/10 | 0 | 0/10 | 0 | 0/420 | 2.3 |
| A seen: form | 0/10 | 0/10 | 0 | 0/10 | 0 | 0/720 | 4.7 |
| B: form | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/875 | 5.9 |
| B opens: form | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/867 | 6.0 |
| A: files (job 5) | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/900 | 6.5 |
| A seen: files | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/803 | 5.4 |
| B: files | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/650 | 4.4 |
| B opens: files | 10/10 | 10/10 | 0 | 0/10 | 0 | 0/966 | 6.3 |
| A: two at once | 0/10 | 0/20 | 10 | 10/10 | 2792 / 4922 | 258/520 | 3.0 |
| A seen: two | 0/10 | 0/20 | 10 | 10/10 | 4916 / 5205 | 505/741 | 5.2 |
| B: two | 10/10 | 20/20 | 0 | 0/10 | 0 | 0/1178 | 8.4 |
| B opens: two | 10/10 | 20/20 | 0 | 0/10 | 0 | 0/1388 | 10.1 |
| A: five at once | 0/10 | 20/50 | 10 | 10/10 | 6375 / 7310 | 698/1018 | 7.3 |
| A seen: five | 0/10 | 21/50 | 9 | 9/10 | 5891 / 7230 | 598/1062 | 7.2 |
| B: five | 10/10 | 50/50 | 0 | 2/10 | 14 / 22 | 27/1563 | 11.4 |
| B opens: five | **3/10** | 43/50 | 0 | 1/10 | 3 / 3 | 103/1979 | 15.7 |
| A: five, 2 in front + 3 behind (nobody typing) | 0/10 | 31/50 | 16 | – | – | – | 8.2 |
| B: five, 2 in front + 3 behind (nobody typing) | 10/10 | 50/50 | 0 | – | – | – | 20.6 |
| A opens: two in one Edge (in front) | 10/10 | 20/20 | 0 | – | – | – | 7.3 |
| B opens: two in one Edge (behind) | 10/10 | 20/20 | 0 | 0/10 | 0 | 0/1615 | 12.5 |
| A opens: five in one Edge (in front, one after another) | 10/10 | 50/50 | 0 | – | – | – | 16.1 |
| B opens: five in one Edge (behind) | 10/10 | 50/50 | 0 | 0/10 | 0 | 0/3275 | 25.1 |

Five = Notepad, an Edge form, Calculator, Explorer, and a second Edge with its own profile (the harness opened that one for both: neither tool can ask for a profile).
The five-in-one-Edge rows mean the shared-browser problem that was being fixed did not show on `210c418`.
Ctrl+L and Ctrl+N behind the typing person (`B opens`): 10/10 each, no keys lost; Ctrl+N's new window held the front for about 1 s in 3 of 10.
I never reproduced the old Ctrl+L/N fault, on `ddf6966` either, so these runs do not prove it fixed.

**Lost keys with `B opens: five`.** I repeated it twice more with keyboard-focus tracking: keys were lost in 5 of 30 rounds in all
(103, 59, 92, 65 and 113 keys). In the last three of those the front or the keyboard went to nothing, or to Calculator, for
10 s or more and was not given back, and keys were still missing after a 5 s grace, so they are lost, not late. In the first two
the front barely moved and I do not know where the keys went. With the apps already open (`B: five`) keys were lost in 1 of 20
rounds (27). cu.exe's replies gave no sign of any of it.

## 4. Wrong without saying so

### Flick (A)

1. **Notepad "replace all" leaves an extra line** (10/10; also the 10 in-front Notepad runs of the mixed scenario).
   File holds `old line one\nold line two\n`. `open {"app":"Notepad","path":"…\\in.txt"}`, then
   `act [{"key":"ctrl+a"},{"type":"alpha line\nbeta line"},{"key":"ctrl+end"},{"type":"\nadded line"},{"key":"ctrl+shift+s"},{"set":"File name:","value":"…\\saved.txt"},{"click":"Save"}]`.
   Reply (success): `did: pressed ctrl+a; typed 20 characters; pressed ctrl+end; typed 11 characters; pressed ctrl+shift+s; typed into ComboBox "File name:"; pressed Button "Save"` … `+ e1 Document "Text editor" = "alpha line⏎beta line⏎⏎added line"`.
   The old file's last line break survives. The same Ctrl+A itself worked. I did not trace the cause.
2. **A date box says set and stays empty** (10/10). Page `<input type=date>` in Edge. `act [{"set":"Delivery date","value":"2027-03-14"},{"click":"Send"}]`.
   Reply (success): `did: set Edit "Delivery date"; pressed Button "Send"` … `+ e46 Text "Order sent"`. The page received `date: ""`.
3. **Background Save As takes the front and takes the person's typing** (59 of 60 rounds with a background note).
   Notepad open behind, person typing elsewhere. Background `act [{"set":"Text editor","value":"alpha line\nbeta line\nadded line"},{"click":"File"},{"click":"Save as"},{"set":"File name:","value":"…\\note-out.txt"},{"click":"Save"}]`.
   Reply (success): `did: set Document "Text editor"; pressed MenuItem "File"; pressed MenuItem "Save as"; typed into ComboBox "File name:"; pressed Button "Save"` …
   `# window "note-out.txtfgh.txt - Notepad"` … `"ialpha line…`. The file is saved under a name with the person's letters in it, their letters are in the
   document, and the front is not handed back. The wrong name is in the diff, but the call says success.
4. **A background drop-down says set and the page never hears** (6 of 10 rounds, the second Edge in the mixed scenario; the background forms otherwise failed with a report).
   `act [{"set":"Name","value":"Grace Hopper"},{"set":"Notes","value":"note of Grace Hopper"},{"set":"Country","value":"Brazil"},{"set":"Gift wrap","value":true},{"click":"Express"},{"click":"Send"}]`.
   Reply (success): `did: set Edit "Name"; set Edit "Notes"; set ComboBox "Country"; set CheckBox "Gift wrap" to on; pressed RadioButton "Express"; pressed Button "Send"`. The page received `country: "Australia"`.

Seen once in a trial run and not in the 10 counted ones: Notepad emoji typed by `type` landed out of order (the reply reported success).

### cu-core (B)

No job was ever wrong without a failure reply. What it does not say is that **the person lost keystrokes** while it opened five apps at once
(section 3): every reply about their apps was normal.

## 5. Where cu-core is worse

| What | Numbers | Likely cause (inferred, not proven) |
|---|---|---|
| `act` straight after `open` of Settings fails | 0/10 (A 10/10); 10/10 after a 4 s pause | `open` returns a start-up window (`pid=8`) that is then replaced, and `act` stays bound to it; a later `state` shows another pid |
| "Calculator has no window" | 1/10 alone; 17 of 30 rounds of `B opens: five` | the same start-up race, worse when the PC is busy |
| Person's keys lost while opening five apps | 5 of 30 rounds | the Calculator start leaving the front on nothing is part of it; the rest unknown |
| Slower at Notepad and Save As | 5.8 v 3.3, 5.8 v 3.6, 4.7 v 2.6 s | not investigated |
| Slower in groups | five behind 11.4 s, mixed 20.6 s, five in one Edge 25 s (A 16 s, in front) | cu.exe takes turns reading and waits to confirm what it wrote |
| No profile choice, no element positions | – | not in its tools |

The Settings steps, exactly: `open {"app":"Settings"}` → success, `Settings pid=8 / # window "Settings"`. Then
`act {"app":"Settings","steps":[{"size":[800,552]},{"click":"Open Navigation"},{"click":"Bluetooth & devices"},{"wait":1500}]}` →
`step 2 (click "Open Navigation") failed: Settings has no window / 2 later steps not run / did: size / Settings has closed`.

Flick's own reported failures, for balance: cannot `set` a number box (`"Quantity" goes from 0 to 0`); cannot reach list item 540
(it reads at most 450 elements in `act`); in the background reads no page in an Edge window it has not shown (`nothing labelled "Name"`),
and after a first read its checkbox "did not change" every time.

## 6. Layer 3 and what switching would take

There is no way to plug cu.exe into Flick without changing it (Codex tools the person connects are extras, and Flick's rules tell the model not to use them), so I did not build one.

| Flick today | cu-core | Gap |
|---|---|---|
| `apps` | `apps` | Flick adds the date and the front window |
| `state {app,find,all}` | `state {app,find,all,read}` | different line format and role names (`Edit` → `TextField`, `ComboBox` → `PopUpButton`, table rows) |
| `open {app,path}` | `open {app,file}` | Flick refuses a path that would run; check or keep that guard |
| `act` click, double/right click, set, type, key, menu, wait, move, size, focus, quit | same names | small spelling work in the tool description |
| `{scroll:id,dy}` +down, points | `dy` −down, notches; `{scroll_to:id}` | convert |
| `{select:id}`, `{toggle:id}`, `{expand:id}` | `click` / `set true\|false` (`select` means text there) | map |
| `{drag:[[x,y],…]}` many-point strokes, checked for ink | `{drag:T,to:T}` | **no counterpart** for drawing |
| `screenshot` (Flick places notes from its scale) | `screenshot` | return origin and scale |
| `point`, `mark`, `for_guide_read`, `for_guide_where` (`desktop.rs` `element`, `Uia::point`) | – | **no counterpart**: nothing gives an element's rectangle |
| `check`, `use` (`mend.rs`, Flick's abilities) | – | unaffected, stays |

Also in `desktop.rs`, needing a home:

- **What the safety layer needs** (`agent.rs`, `safety.rs`): id → (role, name) from the last read, `_view`, `_checked`, `labels` of what was pressed,
  `_agreed`, `_rewrites` ("never type over their words"), and "a question came up first". cu.exe returns none of these; Flick would parse its text instead. This is the large part, and the risky one.
- The screen turn between Flick tasks (`turn.rs`) and "stop, the person switched apps": decide whether cu.exe's own window-per-agent rule replaces them.
- Stop (`epoch`) → MCP `notifications/cancelled`.
- `watch.rs` (`Uia`, `Node`), `picture.rs` (`png`), `marks.rs` (`cloaked`), `install.rs` and the app (`bring`, `press`, `parse_keys`, `app_name`, `FRONT`) keep using `desktop.rs`, so it shrinks but does not go.
- Ship `cu.exe` for x64 and ARM64 inside Flick, one `cu mcp` process per task.
- Not from this test but to check: what cu.exe does with password fields (Flick never reads them).

## 7. What I could not test

- No Bluetooth radio: job 6 reads what the page shows without one.
- x64, display scaling other than 100 %, two monitors, non-English Windows or keyboard, administrator or UAC windows, Office apps.
- cu.exe was cross-built here (`aarch64-pc-windows-gnullvm`), not the CI's build.
- No model in the loop, so how well each engine's replies help a model recover is untested.
- A person's mouse was not moved during the background runs, only their keyboard.
- Ctrl+L/N's old fault: never reproduced.

## Honesty notes on the runs

- Fixed before counting, all my harness's errors: a tiny Edge window, the way Settings was opened, the sign of cu.exe's scroll, a front-window check that counted requests as takeovers.
- Three layer 1 probe runs overlapped the end of an earlier batch and were run again. One `B opens: two` round did not start (the stand-in person never got the front); its typing process stayed alive and typed into the next 14 scenarios, so those were thrown out and run again. All raw files, the discarded records included, are in `results/`.
- Job 3 had 5 more right runs per engine on `ddf6966`, not counted.

## Run it again

See `README.md`. In short: `./build.sh cu && python3 te.py push`, then `python3 te.py go L1 run.py 10`, `./run-layer2.sh 10`,
`python3 report.py <L1>` and `python3 report2.py <L2>`.

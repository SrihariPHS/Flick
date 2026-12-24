# Flick ↔ Nook link on Windows (protocol v2)

Nook can show Flick in its island. Flick still listens, thinks and acts. Nook draws the
state Flick sends and returns what the person pressed. This is the Windows version of the
Mac `Notch.swift` socket protocol. The JSON messages are the same as on the Mac, so one Nook
renderer can serve both.

## Transport

| | |
|---|---|
| Pipe name | `\\.\pipe\Flick.Nook.v1.<SID>`, where `<SID>` is the signed-in user's SID string, for example `S-1-5-21-1004336348-1177238915-682003330-1001`. Get it from `GetTokenInformation(TokenUser)` + `ConvertSidToStringSidW`. |
| Override | Flick and Nook both honour the environment variable `FLICK_NOOK_PIPE` (full pipe path) for tests. |
| Server | Flick. It creates the pipe with `FILE_FLAG_FIRST_PIPE_INSTANCE`, `PIPE_ACCESS_DUPLEX`, `FILE_FLAG_OVERLAPPED`, `PIPE_TYPE_BYTE \| PIPE_READMODE_BYTE \| PIPE_REJECT_REMOTE_CLIENTS`, one instance. |
| Access | Security descriptor `D:P(D;;GA;;;NU)(A;;GRGW;;;<SID>)`: network logons are denied and only the current user may open it. The default Medium integrity label keeps Low integrity processes (sandboxed browsers and so on) out. |
| Client | Nook. `CreateFileW(name, GENERIC_READ \| GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL)`. If the pipe is busy or missing, retry later. Don't spin: wait about 2 s, or for Flick to start. |
| Framing | UTF-8 JSON, one object per line, each ending with `\n` (0x0A). No `\r`. Lines can be up to 1,000,000 bytes. Longer input closes the link. |
| Order | Flick sends `{"hello":"flick","version":2}` first, then a full `state`. After that it sends `state` whenever something changes, and only when it changed. |
| Backpressure | Flick never blocks on Nook. If Nook stops reading and Flick's write queue passes 4 MB, or one write doesn't finish within 2 s, Flick drops the link. Keep a reader running. |

### Checking the other end

Flick checks the client with `GetNamedPipeClientProcessId`, then confirms that:

1. the process token's user SID is the same as Flick's, and
2. the process image (`QueryFullProcessImageNameW`) has the file name `Nook.exe`.

The first time a given `Nook.exe` path connects, Flick asks the person, once per Flick launch:

> **Show Flick in Nook?** You can then type, talk and answer Flick from Nook. Nook will see your requests and Flick's replies, and can send requests to Flick. You can turn this off in Flick's settings under Controls.

**Allow** saves the full image path. Later connections from that path attach without asking.
**Don't allow** refuses that path until Flick next starts. Any other executable is closed
without a prompt. Turning off **Let Nook show Flick** in Flick forgets the saved path and
closes the pipe.

Nook should check the server too: `GetNamedPipeServerProcessId`, with the same user SID and
the image file name `Flick.exe`. Then close the handle if either is wrong.

Both checks have the same limit. Code already running as the same user can still pose as
either app, as it could on the Mac. The checks keep out other users, network clients,
sandboxed processes and anything that isn't named like the right app.

## What Flick does while Nook is attached

* Flick hides its own pill and composer, and its tray icon stays in place.
  (On the Mac the menu bar item hides. On Windows the tray icon stays, because it holds Quit.)
* Flick's hotkeys still work. When Flick wants its typing box, it sends `{"show":"show"}` and
  Nook opens its island composer.
* When the link drops, Flick shows its pill again if a task, call, pause or approval is in
  progress. Otherwise it stays quiet until the next hotkey.

## Opening Flick when Nook is on the PC

`src/handoff.rs`. Flick asks Nook to show it when all of these hold: **Let Nook show Flick** is on in
Flick, Flick is set up, Nook's own `settings.json` has `"flick.show": true`, and the program behind
`HKCU\Software\Classes\nook\shell\open\command` is a `Nook.exe` that exists. Flick runs that program
itself, so nothing else that has claimed `nook://` can take its place.

| | |
|---|---|
| You open Flick | `Nook.exe --link nook://flick/open`. This starts Nook if it's closed. Flick's own pill waits up to 8 s for Nook to attach, not counting the time you take to answer the question above, and then opens by itself. |
| You sign in to Windows | The Run entry has `--login`. If Nook is running it gets `nook://flick/here`, and it looks for Flick itself when it starts later. Neither app comes forward. Flick waits 25 s before putting its pill back. |
| Flick's shortcuts | Never wait. If Nook isn't attached, Flick's own pill opens at once. |

After Nook hasn't come once, or you said **Don't allow**, Flick doesn't wait for it again until it has attached.

Flick opens the pipe once it has been set up, so Nook's question never comes up over the first steps.

Nook carries a copy of Flick and runs it with `--quiet --from-nook` when the person connects Flick, and again after an
update of Nook that brought a newer one. That installs it as usual, without a desktop icon, and starts it quietly. If a
newer Flick is already on the PC, that one stays.

For tests, `FLICK_NOOK` names the `Nook.exe` to use and `NOOK_DATA` its settings folder.

## Flick → Nook

```json
{"hello":"flick","version":2}
{"state":{ ... see below ... }}
{"level":0.42}
{"show":"show"}
```

`level` is the microphone level from 0 to 1, rounded to 0.01. Flick only sends it after
`{"do":"watch","on":true}`, during a call, when it changed by more than 0.04.

### `state` fields

Keys are sorted. Every field is always present.

| key | type | meaning |
|---|---|---|
| `phase` | string | Short status line, for example `Listening`, `Working`, `Needs approval`, `Done`, `Your turn`. |
| `mark` | string | Status glyph name. It uses the Mac SF Symbol names. See the mapping table below. |
| `busy` | bool | A model task is running. |
| `quick` | bool | A local quick action is running (no model). |
| `call` | bool | A voice call is on. |
| `paused` | bool | The task is paused and can be resumed. |
| `failed` | bool | The last task failed. |
| `muted` | bool | The call's microphone is muted. |
| `hearing` | bool | Speech is being heard right now. |
| `listening` | bool | The microphone and recogniser are ready. |
| `preparing` | bool | The microphone or speech model is starting. |
| `ready` | bool | The agent is connected and can take a request. |
| `pending` | bool | A submit is being prepared. |
| `canSubmit` | bool | A `submit` would be accepted now. |
| `question` | string ≤1000 | The request being worked on. |
| `answer` | string ≤20000 | Latest answer or result text. |
| `reply` | string | The reply shown under the call controls. |
| `caption` | string | Live transcript during a call, or task detail while working. |
| `hint` | string | One-line hint, for example a missing permission. |
| `attachment` | string | Name of the attached context, or empty. |
| `pinned` | bool | Pinned context is set. |
| `focus` | string | Target app name, or `Private`. |
| `private` | bool | Private mode. |
| `draft` | string | Composer text. |
| `draftNumber` | int | The number of the last `draft` or `submit` Nook sent, echoed back so Nook can ignore stale drafts. |
| `outcome` | string | `""`, `verified`, `observed`, `done`, `reported`, `partial`, `ask`, `blocked`, `retry`, `stopped`, `answer`, `reply`, `paused`, `error`. |
| `unread` | bool | There's a result the person hasn't seen. |
| `queue` | int | Queued drafts. |
| `started` | number | Task start, Unix seconds. |
| `callStarted` | number | Call start, Unix seconds. |
| `access` | string | Approval prompt text, for example `Send in Outlook?`. Empty means there's no prompt. |
| `accessKey` | string | Identifies the prompt. Send it back with `answer`. |
| `engine` | string | For example `Codex · Medium`. |
| `claude` | bool | Always `false` on Windows for now. |
| `model` | string | Selected model id, or empty for the default. |
| `fast` | bool | Fast service tier. |
| `effort` | int | 0 to 4 (`low` … `max`). |
| `models` | array | `[{"id":"…","name":"…"}]` choices for the current engine. |
| `room` | string | `quiet`, `normal` or `noisy`. |
| `onlyNamed` | bool | Only respond to "Flick, …". |
| `videoMode` | bool | Video mode (ignore speech from playback). |
| `voiceUnmute` | bool | "Unmute" by voice is allowed. |
| `tuck` | bool | Always `true`: Flick has no composer window to put away. |
| `control` | bool | Flick can control apps. Always `true` on Windows, because UI Automation needs no permission. |

### Version 2

What Flick's own pill says, so Nook says the same. Everything above is still sent.

| field | type | |
|---|---|---|
| `title`, `note`, `words` | string | The pill's line, the quieter one under it, and the reply to read. |
| `sign` | string | The mark, by the name Nook has a picture for. |
| `attention`, `lasting` | bool | Something went wrong. The question is one that Allow settles for good. |
| `behind`, `behindNext` | bool | Working in the background, and whether the next task will. |
| `row` | array | Every Flick in order: `id`, `title`, `hue` (0 to 4), `open`, `working`, `call`, `alert`, `sign`, `attention`, `unread`, `quiet`, `stopped`. |
| `full` | bool | There are five already. |
| `lacks` | array | What a Mac can do and Windows can't yet, so Nook doesn't offer it. |

### `mark` → Segoe Fluent Icons

| mark | glyph | | mark | glyph |
|---|---|---|---|---|
| `waveform` | `\uE720` Microphone | | `checkmark.circle.fill` | `\uE73E` CheckMark |
| `ellipsis.circle` | `\uE712` More | | `checkmark.seal.fill` | `\uE930` Completed |
| `cursorarrow.motionlines` | `\uE7C9` TouchPointer | | `exclamationmark.triangle.fill` | `\uE7BA` Warning |
| `exclamationmark.circle` | `\uE783` Error | | `pause.circle`, `pause.circle.fill` | `\uE769` Pause |
| `text.bubble` | `\uE8BD` Message | | `gearshape.2.fill` | `\uE713` Setting |
| `clock.badge.exclamationmark` | `\uE823` Recent | | `cursorarrow.rays` | `\uE8B0` Mouse/Select |

## Nook → Flick

Every message is `{"do":"<verb>", …}`. Flick answers each one with a fresh `state` if
anything changed. Flick ignores unknown verbs.

| verb | fields | effect |
|---|---|---|
| `hello` | `version: int` | Which version Nook speaks. Until it says 2, Flick sends the version 1 state. |
| `watch` | `on: bool` | Start or stop `level` messages. |
| `front` | `on: bool` | Nook's island is in front and focused. While it is on, Flick doesn't treat clicks and keys in Nook as the person taking the PC back from a task. |
| `opened` | | Nook opened its composer. Flick warms up the agent connection. |
| `draft` | `text`, `number` | Replace the draft (≤20000 characters). |
| `submit` | `text`, `number` | Replace the draft and submit it. |
| `talk` | | Start a call if none is running. |
| `hangup` | | End the call. A running task continues. |
| `mute` | | Toggle mute. |
| `stop` | | Stop the task. |
| `pause` / `resume` | | Pause or resume the task. |
| `discard` | | Forget the paused checkpoint. |
| `answer` | `key: string`, `allow: bool` | Answer the approval prompt. It is ignored unless `key` equals the current `accessKey`, so a stale tap can never approve a newer prompt. |
| `new` | | Start a fresh conversation when idle. |
| `seen` | | Mark the result as read. |
| `attach` | `path: string` | Attach a file as context. |
| `clipboard` | | Attach the clipboard text. |
| `pin` | | Toggle pinned context. |
| `detach` | | Remove attached context. |
| `next` | | Move the next queued draft into the composer. |
| `library` | `tab: int` | Open Flick's settings (0 Memory, 4 Voice). |
| `engine` | `model?`, `fast?`, `effort?` | Change the model when idle and not on a call. |
| `add` / `turn` / `close` | `id` (not for `add`) | Another Flick, up to five: a new one, open that one, or close it. |
| `endCall` / `halt` | `id` | End that one's call, or stop its task. |
| `behind` / `behindNext` | `on: bool` for the second | Carry on in the background, or run the next one there. |
| `dropped` | | Discard the paused task and what was said about it. |
| `clearHint` | | Put the message in the box away. |
| `room` | `text: "quiet"\|"normal"\|"noisy"` | Set the room type. |
| `onlyNamed` / `videoMode` / `voiceUnmute` | `on: bool` | Call settings. |
| `quit` | | Quit Flick. |

## Rules both sides keep

* Nook never decides anything consequential. Approvals stay with the person, who taps
  **Allow** or **Deny** in Nook. Each answer must carry the `accessKey` it answers. Each Allow
  covers one step.
* Flick only reports what happened. `outcome: verified` or `observed` means Flick saw the
  evidence. `reported` means the model said it was done and Flick couldn't confirm it.
* Drafts can be private. When `private` is true, Nook mustn't persist `draft`, `question`,
  `answer` or `reply`.

## Testing without Flick

Set `FLICK_NOOK_PIPE=\\.\pipe\Flick.Nook.test` for both apps. Flick's CI checks the link
with `Flick.exe --nook-probe`. That connects as a client, prints the hello and the first
state, sends `{"do":"watch","on":true}` and exits. Real use needs the image name check, so
the probe only works against a Flick started with `--nook-test` (which skips the name check
and the prompt and is refused unless `FLICK_NOOK_PIPE` is also set).

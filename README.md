<img src="Flick.png" width="88" alt="Flick app icon">

# Flick

Tell your computer what to do, by typing or by voice. Flick does the clicking and typing.

## Install

### Mac

Open **Terminal** (press ⌘ Space, type `Terminal`, press Return), paste this and press Return.

```sh
curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash
```

Flick opens and takes it from there, one step at a time:

1. **Let Flick use your Mac.** Flick opens the right page of System Settings and puts a bar beside it. Drag the Flick icon from the bar into the list. Flick notices and moves on.
2. **Let Flick hear you.** Press Allow. You can skip this and type instead.
3. **Sign in with ChatGPT** in your browser. Flick fetches what it needs for this by itself.
4. **Try one.** Pick an example and watch.

You can skip any step or close Flick halfway. It carries on where you left off, and **Settings → General → Welcome guide** opens it again.

Needs macOS 26 or later, a Mac with an Apple chip (M1 or newer), 1 GB of free space and a ChatGPT account.

### Windows

Press **Start**, type `PowerShell`, press Enter, then paste this and press Enter.

```powershell
irm https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/Install.ps1 | iex
```

Flick opens, gets itself ready and asks you to **sign in with ChatGPT**. If Windows has the microphone off, Flick opens the right page and shows you which switch to turn on. Then pick an example and watch.

Needs 64-bit Windows 10 or 11 (Intel, AMD or ARM), 700 MB of free space and a ChatGPT account. More in the [Windows guide](Windows/README.md), with the download for anyone who would rather not use PowerShell.

### Linux

Flick also has a normal Linux app window with the same Mac-inspired pill. Run `python3 Linux/flick.py --self-test` to check the local adapter, then `python3 Linux/flick.py` to open it. `Linux/install.sh` installs a desktop entry for the current user. Claude Code is optional for direct open, type, key and window-list commands, and powers the broader action lane when it is installed.

### Update or remove

|  | Mac | Windows | Linux |
| --- | --- | --- | --- |
| **Update** | Paste the same line again, or **Settings → About → Update** | Paste the same line again | Run `Linux/install.sh` again |
| **Go back** to the one you had before | Add ` -s -- --previous` to the end of the line | See the [Windows guide](Windows/README.md#going-back) | Keep the previous copy of `Linux/flick.py` |
| **Remove** | Add ` -s -- --uninstall` to the end of the line | **Settings → Apps → Installed apps → Flick → Uninstall** | Remove `~/.local/share/flick-linux`, `~/.local/bin/flick` and the desktop entry |

An update keeps your settings, your sign-in and what you allowed. If anything goes wrong, the copy you had stays. Both lines check the download against the SHA-256 in [latest.txt](latest.txt) before using it. That shows it is the file this project published. Flick isn’t notarized by Apple or signed for Microsoft, so they haven’t checked it.

## Use it on a Mac

Flick is a small voice and text companion for controlling your Mac. Start a call, ask it to do something, and keep talking while it works. Everything happens in one floating pill. You ask, watch, talk, read, approve and follow up there. Settings has its own box.

- During a call or task, click the **keyboard** or the status text to type to Flick. Press Return to send. You can type while muted.
- While a task runs the pill says what it is really doing, such as **Reading inside 14 files** or **Pressing “Save” in Mail**, with your own request underneath. It keeps its size. Pause and Stop stay within reach, and VoiceOver hears each step.
- When Flick changes files, settings it repaired, or fills in a form, the pill offers **Undo**. “Undo that” works too, even offline.
- The pill stays until you dismiss it. **Esc** or **×** closes the typing row over a task or a call, and hides the pill at rest. Your draft is kept.
- The **paperclip** adds files, screenshots, selected text, clipboard contents or the current app. Its menu also offers background work.
- Click **＋** beside the pill or press **⌥⌘.** to open another Flick. Up to five can share the row. Click a compact pill’s coloured mark to switch back. Calls mute when you leave them and resume when you return, unless you muted them yourself. The red button ends that call without stopping its task.
- Ask “Show me where” or “Explain this screen” for numbered notes. Click a highlighted target to clear its note, or say “Clear annotations” to dismiss them all.
- Right-click the pill for new chat, recent requests, steps, call options, its position, Settings and Hide.
- Drag the pill by its words or its top edge. Double-click the top edge to put it back.

This is experimental software that can interact with real apps. Expect recognition errors, slow turns and occasional incorrect success reports. Start with reversible tasks and check the result yourself.

### Everyday help

Ask in your own words, in any language your model knows. Spelling doesn’t matter.

| Say | What happens |
| --- | --- |
| “My wifi keeps dropping out”, “no sound”, “it’s really slow” | Flick checks the real state first (network, sound, storage, battery, printers and more), says what it found and offers a repair. It reads the result back before calling anything fixed. |
| “Show me how to make this a PDF” | It outlines one thing to click at a time and waits for you. Ask a question half way, or say “just do the rest”. |
| “Where’s that rental agreement?”, “When does my lease end?” | It searches names and what is written inside documents, scans and photos of paper, then answers and names the file. |
| “Fill in this form with my details” | It fills a copy, lists what is still empty and leaves signatures and declarations to you. Nothing is sent. |
| “Put my downloads into folders”, “get rid of duplicate photos” | It never replaces a file. Large changes and anything going to the Trash are shown first. |
| “Can you learn what I’m about to show you?” | A card shows what Flick is watching, step by step. Do it once, pointing and saying what you mean if that helps, then press **Done**. After that, ask for it by name. Password fields and password managers are skipped, and **Stop and forget** keeps nothing. See or forget what you taught it in **Settings → Memory**. |
| “Tell me when this export is finished”, “When the video ends, close the window” | Flick watches the words in that one window, on this computer, and a small card says so until it happens. No picture is taken and no model is used while it waits. |
| “Put this one here, and that one there” | During a call, rest the pointer on each thing as you say it. |
| “Save my phone number for forms” | Kept encrypted on this computer. The model sees only that it exists. Passwords, PINs and card numbers are refused. |
| “Write this up for my daughter” | A summary of the problem and what was tried, for you to read and send. |

Limits worth knowing: Flick can’t see app permission lists or login items for you, or pair Bluetooth devices by itself. Learning by watching keeps the names of the controls you used, not a recording, so a button with no name has to be explained in words. Flick does nothing by itself at a set time, and says so if you ask it to. There is no phone app.

## Fast navigation and pointing

- Say “scroll down”, “zoom in”, “next tab”, “reset zoom” or “find on this page”. Short, complete navigation requests can finish recognition after ten quiet audio blocks (320 ms). Longer instructions and consequential actions retain more time for corrections.
- Say “show my cursor” or double-snap during a call to highlight the pointer. The experimental detector listens for two sharp sounds about 0.2 to 0.7 seconds apart. Similar sounds can trigger it. It only highlights the cursor. It cannot approve, click or send.
- Hover over a button and ask “What is this button?” Flick checks the front app’s accessibility label locally when computer use is enabled. Keep the pointer still. “Hide highlight” clears the ring.
- Direct navigation reports dispatched input. It cannot always verify that the receiving app responded. The native test harness measures event preparation and the call preview checks delivery inside an isolated process.

## Things to ask

- Flick listens to voice requests and displays replies as text. Say “Repeat that” to show the last answer again.
- Ask for facts, such as “Find me a quiet walk near a station and check the weather”. With Codex, Flick searches the web directly and names its source, so it doesn’t need your browser. Searches go to your Codex provider. Say “open” or “show me” when you want the site itself.
- Ask for a drawing in Freeform or Excalidraw, such as “Draw a castle and keep adding detail until I stop you”. Flick compares the picture before and after each stroke, which needs Screen Recording access.
- Give files by their path: “Open ~/work/plan.txt, add a line and save it” or “save this as Plum in my work folder”. Flick opens the file straight away and saves into the folder you named. It won’t open anything that would run, such as a script or an installer.
- Ask for changes in Finder, such as “rename a.txt to notes.txt and make a folder called Archive”. A rename never goes over another file.
- If your allowance runs out, the request is kept. Press Play or say “resume” when there is more.
- When Flick can’t confirm a result, you still get its answer, followed by the part it couldn’t confirm.
- Say “Help me fix my Mac” for a local help prompt or “Show startup apps” to open Login Items. Show Flick an alert and ask where it came from. Only approve removal after checking the exact app.
- During dictation, say “comma”, “full stop”, “question mark”, “exclamation mark”, “colon” or “semicolon” on its own to insert punctuation.
- For a practice room, try “Wait for me to join, then go back and change 3,000 chips to 6,000. Keep the players and bots and resume once.” Flick can wait for evidence of joining in the active app. If the app does not expose that status, say “I’m in”. Use practice games without real stakes.
- Say “Show a popup saying remember the oven” or “Dismiss popup”. The local note floats over the current app. Flick keeps a single note and replaces it on the next request.
- Ask “Where do I click to create a new card?” for guidance. A control with a readable location can be highlighted without clicking it.
- Correct an active request with “Actually…” and the revised choice. Flick can use the current screen to interpret misheard words. Old choices alone do not authorize a new action.

Run `python3 test/live_desktop.py "$PWD" 1 practice corrected replay guide` to exercise the configured model on fictional screens. These tests use the signed-in account. The replay case supplies a transcript. The standalone audio harness in `test/SpeechReplay.swift` accepts audio file paths and exercises the local recognizer separately.

### Microphone and transcript checks

Flick opens the microphone while Parakeet loads. “Listening” requires both the first input buffer and a ready speech decoder. After a call the decoder stays loaded for 45 seconds for quick redials. Its phrase state is reset immediately. A stalled input restarts automatically. Silence alone never triggers a restart.

To test a local build outside an active call, create a synthetic sample with `say -o /tmp/flick-blue.aiff "Please choose the blue color and show me the next page."`. Run `FLICK_TEST_SPEECH=/tmp/flick-blue.aiff ~/Applications/Flick.app/Contents/MacOS/Flick --exercise-call`. This opens the real microphone, injects the sample directly into the recognizer, forces a device interruption and redials. Each phase must recognize “blue”. It sends no commands to the provider and prints no transcript.

### Personal voice focus

Right-click the pill, choose **Settings → Voice → Set up my voice** with no call running. Turn down nearby speech and read the passage until the progress bar fills. Setup checks three samples for consistency and stores a single 512-value speaker profile in `~/Library/Application Support/Flick/speaker-camp-v1.dat` with owner-only permissions. Setup audio stays in memory. Use Delete profile to erase it, or switch matching off between calls.

The speaker model checks phrases locally alongside transcription. It filters strong mismatches. Very short, late and uncertain samples pass through normal speech checks. It cannot separate two simultaneous voices or authenticate the user. Accepted words still follow Flick’s usual provider settings. The model comes with Flick.

### Using Flick in Nook

Turn on Flick in Nook and approve the connection in Flick. Nook can then display requests, drafts, transcripts, answers and approval prompts, including during private sessions. Flick still runs the call and controls the Mac. The same shortcuts work in the notch. Disconnect Nook or turn off **Show Flick in Nook’s notch** in Flick’s Settings to return to the standalone interface.

The local connection uses a private Unix socket. Flick checks the peer’s code signature and saves the approved signing requirement. Each action approval must match the currently displayed request.

## Build it yourself

You need an Apple silicon Mac with macOS 26 or later and Apple’s Command Line Tools with the macOS 26 SDK or later. This builds Flick in `~/.flick/src`, signs it with a key made on your Mac so its permissions last from one build to the next, and installs it:

```sh
curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash -s -- --source
```

From a checkout, `./build.sh` fetches what it needs, checks it, and leaves the app at `~/Applications/Flick.app` or wherever `FLICK_DEST` says. It never touches a running Flick unless that is where you point it.

| Variable | For |
| --- | --- |
| `FLICK_DEST` | where the finished app goes |
| `FLICK_VERSION`, `FLICK_ID`, `FLICK_MACOS` | the version, bundle identifier and oldest macOS it is built for |
| `FLICK_SIGN` | the certificate to sign with, instead of `Flick Local Signing` or none |

The speech runtime, the speaker library and Python come from pinned releases with fixed checksums. Their licences are inside the app, in `Contents/Resources`.

## Release

```sh
./release.sh 1.0.0
```

This builds the Mac app, checks it, takes the Windows programs GitHub built and tested for the same commit, publishes them as `v1.0.0`, and then points [latest.txt](latest.txt) at them. Both install lines, and every Mac’s **Settings → About**, read that file. Nothing changes for anyone until the last step.

**Always sign with the same key.** macOS ties the permissions people gave Flick to the certificate it is signed with. A release signed with another one looks like another app, and everyone has to allow Flick again. `latest.txt` names the key as `mac-signer`, and `release.sh` stops if this Mac doesn’t have it. Export `Flick Local Signing` from Keychain Access, with its private key, and keep that file and its password somewhere safe. If it is ever lost, `./release.sh 1.0.0 --new-signer` starts again with a new one, and the guide walks people through allowing Flick once more.

`./release.sh 1.0.0 --build-only` builds and checks everything into `dist/` and publishes nothing.

## First run

- **⌘ →** opens the pill ready to type. Try “Open Calculator.” Press Return to send. The keyboard then goes back to your app.
- **⌘ .** starts or ends a voice call. Wait for Listening. Mute pauses microphone input. Use the pill to add a typed follow-up during a task.
- **⌘ ,** opens Settings while the pill has the keyboard.
- **Escape** closes the typing row, or hides the pill at rest. Use Stop to cancel work.

The first time, Flick fetches a small speech model (about 130 MB) in the background and tells you how far it is. You can type meanwhile. **Settings → Voice** offers a more accurate one (730 MB). Both are checked against fixed checksums, kept in `~/Library/Application Support/Flick/models` and used on your Mac.

If you turn a permission off later, Flick says so when it matters and shows the same guide again.

Flick includes its own copy of the cu-core controls (`engine/`), which run inside the app and share its Accessibility permission. If Flick is not yet approved, it falls back to a separately installed `cu`.

`engine/cu3/` is a copy of [cu-core](https://github.com/SrihariPHS/cu-core) 3.2, and does the work both in front of you and behind your windows (`cu3.py`), also while you are in a full-screen app. It runs a whole batch in one go and stops by itself before a button that needs your yes, on top of Flick's own checks. Flick's own engine still draws along a path and takes the pictures, and does everything when 3.2 is switched off.

On the same ten requests, three times each, in one test app, so yours may differ:

| | Flick's own engine | cu-core 3.1 (when measured) |
|---|---|---|
| Behind your windows | 26 of 30, 5.3 s each | 30 of 30, 3.3 s each |
| In front | 30 of 30, 4.0 s each | 30 of 30, 4.2 s each |

`touch ~/.flick/cu3-off` goes back to Flick's own engine at the next start of Flick, and `FLICK_CU3=behind` keeps 3.2 to work behind your windows. To compare, run `python3 test/live_controls.py` with `FLICK_CU3=1`, `behind` or `0`, and with `BACKGROUND=1` for work behind your windows. Two checks need no model: `zsh test/cu3-test.sh` stays behind your apps, and `zsh test/cu3-test.sh front` takes the pointer for half a minute.

Simple navigation can run locally. During calls, “go back” uses screen context so Flick can choose an in-app control.

## Bring your own model

Flick uses your own CLI sign-in and usage allowance. It starts Codex app-server and starts with the local model defaults in `bridge.py`. No model weights, credentials or subscription are included. To override the model, create `~/Library/Application Support/Flick/models.json` and restart Flick. For example, if your account supports these settings,

```json
{
  "model": "gpt-6-luna",
  "serviceTier": "priority",
  "claude": "sonnet"
}
```

All keys are optional. Remove unsupported tier or model settings. You can also choose the agent, model and speed in Flick's settings. Those choices take priority over the file. The Codex menu lists the models your own account offers, with a Normal or Fast switch. Claude offers Sonnet, Opus and Haiku and needs a signed-in Claude CLI. Flick always runs Claude with fast mode off, because that is billed separately from a plan. Flick fetches the part of Codex it needs, at the version it was tested with, and uses only that. Arbitrary HTTP endpoints are not supported.

## What runs where

Swift handles hotkeys, local speech recognition, memory, app launches and quit requests. Model-driven Mac actions require a compatible `cu` executable with MCP support. Flick uses a local foreground guard with both Codex and Claude. It disables alternate computer-use routes in its own Codex process. This leaves the global provider configuration unchanged.

Flick brings the app forward and checks its visible window before each control step. Closing, opening or switching a window inside the same app pauses a batch, reports the measured change and continues from fresh state. Another app coming to the front stops it. A new inspection can bring the target back. A focus change during a single dispatched step cannot undo that step. For a one-request exception, start with “In the background, …”. Some operations still require a visible window. The exception does not carry over to the next request.

Final speech and typed requests share the same dispatcher. Partial transcripts may warm the installed app index. Exact launches, saved site favourites and shortcuts can run locally. The normal tool-using turn returns both the answer and structured task details. Freeform can require a separate routing step before capturing the board. Window placement checks final geometry. A read with an exact supporting excerpt can be labelled Observed. Changes and ambiguous results still use a separate evidence check. Reversible tasks can try different approaches while the observed state changes, with a limit of six recovery turns. Missing evidence after a successful action allows a read-only check. A result whose wording was already on screen counts only when it sits on a line that is new since the request began, such as a status that flips from Not complete to Complete. A failure message or a negation that contains the same words, a line where only numbers changed, and unrelated new lines never count. Uncertain writes are never automatically replayed.

Try “Open X”, then “Save that in Safari as a favourite”. Once Flick confirms the save, “Open X” can dispatch directly to Safari without a model call. The browser may still need time to launch and load the page. Favourites store an HTTPS host, browser and spoken name. They do not store page paths, credentials or arbitrary commands. To change a favourite, teach the new browser for the same site. Forget it in Memory.

Starting to type can warm the provider and the guarded control connection. For an instruction that names no other app, a request with a pointing word (such as this, that or it), or a short follow-up, with automatic computer access enabled, Flick may send a bounded accessibility read of the foreground window with the request. It also names the control under your pointer and any text you have selected, so “close this one” or “fix this” needs no description. If that spot has no readable label, it may attach a picture of the window. Password fields are never read. Plain questions do not send the screen. Turn off **Use the pointer for “this” and “here”** in **Settings → Computer use** to stop sending it. It skips this prefetch for attachments, review, background work and drawing. A changed window invalidates the read. Prefetch never counts as evidence that an action succeeded. The verifier uses a separate ephemeral thread on the running provider.

Requests start in a fast lane (`live.py`, with `claude_lane.py` for Claude). The model streams short commands, and Flick runs each one as soon as it arrives, so the first click can land while the rest of the plan is still being written. The Mac app uses a speed-first completion path like TerpPilot, with a compact planner prompt, a short 150 ms settling poll and incremental screen reads when the same window remains in place. Ordinary work uses the fresh action read instead of starting a second model turn. Risky or uncertain actions keep the independent check. Set `FLICK_SPEED_FIRST=0` to restore checking for every claimed result. Risky steps and Return always run alone. A task counts as done when the result appears on screen or a window measurably changes. If the fast lane gets stuck, it hands what it has learned to the slower, more thorough lane described below. A brief outline marks the control Flick is about to use. The newest request comes first, and earlier work that is still wanted follows. During a call, Flick holds its next step while you are speaking and replaces the remaining plan when you correct it. It also waits for a gap in your typing before it types.

Each new model request starts with fresh provider context. When a request names an installed application, Flick filters prior turns by application, uses the matching context for both execution and verification, and checks tool targets against the named apps and their aliases. Changing the named apps mid-turn interrupts the old worker. A request without an app name can still use conversational context. Matching uses whole names, so ordinary words that are also app names can be ambiguous. Name all required apps for cross-app work.

Flick acts by default. If a reply asks a question, or claims an action when no tool ran, the host sends one continuation to look, act or decide. Deleting, discarding and paying pause for Allow or Deny in the pill, even with automatic access on. So does a “Yes”, “OK” or “Replace” that answers a question about deleting or replacing something, every time. A Send, Publish, Post or Submit you asked for goes ahead without a question when **Use all apps without asking** is on and a second reader agrees it is what you asked for, and so does taking one thing you named off a list (Remove). Otherwise a send needs your approval, and so does a line end typed into a box that sends on Return. Asking for a draft is not asking to send. Flick remembers what you allow so long tasks keep going: Always allow on a send, post or submit covers that kind of step in that app from then on, and an Allow on a delete or payment covers the rest of the task. Bets, uninstalling, resetting, shutting down, closing without saving, cancelling a plan and turning off protection ask every time, and so does a send the request didn’t ask for. Private mode neither uses nor saves approvals. During a call you can say “allow”, “send it” for a send, or “deny” once the prompt is showing. If Claude falls back to the thorough lane, that lane has no prompt, so it stops and asks in text instead. The check works on common keys and on what a control is called, in English and in the languages listed in `words_abroad.py`, so it can miss a control with no name or one in another language.

Flick’s own tools are Python functions in one registry (`kit.py`), such as `files.find` and `mend.check`. The model asks for one by name and Flick runs it beside the main loop, so you can keep talking, and new words stop it. Every tool shares one way to ask you first and one undo journal, written before the change starts so a crash half way can still be undone. `Hands.swift` reads and fills documents, `Mend.swift` reads and repairs settings, and `sizes/` measures folders.

`sizes/` is written in [Blood](https://github.com/anomalyco/blood). On one full Mac it measured seven large folders in 1.6 s where the Python took 11.9 s, with matching totals. Blood is a pre-alpha language whose own README advises against production use, so it is opt-in: build with `FLICK_BLOOD=1`. That fetches a 122 MB compiler pinned by checksum. The program only reads, and without it Flick measures with Python. That is also why the rest of Flick isn’t written in it.

Opening a site switches to a browser window already showing that page. Background tabs are not searched. “Open settings” works when one installed app's name ends that way.

Flick checks early requests for help against the original objective and recent tool observations. When a safe approach remains, it carries the unfinished work and prior attempts into the next turn. A foreground action returns fresh state from the same window. The bridge stops on lost focus, denial, unresolved side effects, repeated attempts without progress, or the recovery limit. For protected tasks, automatic preparation is limited to inspection, app activation and list selection. These checks use model judgement and can miss a possible approach.

Flick learns from requests made through Flick. It does not monitor unrelated work. It considers up to seven choices per task and scope over 60 days, requiring at least three verified votes and a two-thirds majority. A general browser default requires choices across different sites. Explicit preferences take priority over inferred ones. A one-off instruction overrides both for that request. Private sessions skip learning and replay. Model calls may take tens of seconds and use your provider allowance.

Speech recognition runs locally. Transcripts, attached content, relevant memory and computer-use observations can go to the selected provider. Local history and memory live in `~/Library/Application Support/Flick`. Private mode skips Flick's local history and memory. It does not change provider retention. Observe-only restricts the local Mac proxy to read operations. It is not an OS sandbox. Keep automatic approvals off unless you understand the scope. Avoid sensitive apps and unattended use.

## Development

Run `./test/all.sh` for every Python check side by side, `./test/typecheck.sh` to see whether the app compiles, and `zsh test/agent-test.sh` for the app’s own logic. Opt-in live tests use your provider account or desktop. `python3 test/live_simulator.py` runs the bridge against a simulated timeline whose first control fails, with an unrelated task in front. It checks the final state independently. `python3 test/live_recovery.py` evaluates early handoffs with synthetic screen descriptions. `python3 test/live_desktop.py` runs short, vague and misspelled requests on a simulated multi-window desktop and checks the final state. `python3 test/live_tools.py` asks for files, forms, repairs and routines in a throwaway home folder and checks the folder afterwards. Choose the model with `FLICK_CLAUDE=haiku` or `FLICK_MODEL=gpt-6-luna`. None of these drives real apps. `python3 test/live_switch.py` checks a switch to a named app without a matching goal and declines desktop access. `python3 test/live_intent.py` evaluates interpretations without dispatching actions. `python3 test/live_bridge.py` observes running apps. Swift flags `--teach`, `--launch` and `--desktop` exercise isolated memory, Calculator and a two-window layout respectively. The latter tests require the fixture apps to be closed, change focus and close the apps they launched. None tests microphone transcription.

The app uses SwiftUI and AppKit. Start with `Flick.swift` for the panel and lifecycle, `Voice.swift` and `Parakeet.swift` for speech, `Quick.swift` for local app routing, and `bridge.py` for provider integration.

MIT licensed. External tools, models and dependencies retain their own terms.

### Continuous voice calls

Press **⌘ .** and wait for Listening. Say “Open Safari”, then “YouTube”. A known site or saved favourite can join an in-progress browser launch. For up to 12 seconds after launch, a bare destination can also use that browser while it stays in front. Say a full request if you switch apps.

Keep talking during model work. Flick steers the active Codex turn when possible and groups waiting fragments in spoken order when the provider is busy. Claude takes new speech straight away too. If the provider explicitly rejects an update as the turn ends, Flick carries the voice input into the following turn. Stop cancels queued speech. Mute clears the browser context. Only final transcripts can trigger actions.

### Replies and memory

Answers, verified results and blockers appear below the call controls. They stay until you close them. The chevron folds a reply away. A sensitive reply waits behind **Show**.

### Saved shortcuts

In Memory, choose Note or Procedure for reference text. Choose Shortcut for an executable sequence. Give it a name, choose an app, project or Everywhere, and enter up to six launch commands joined by “and”. You can edit or forget shortcuts in the list. Only explicitly named shortcuts respond to “Run [name]”. Reusing a name in the same scope replaces its steps. Private mode disables saved shortcuts.

Try “Save shortcut called Morning to open Safari and open YouTube”, then “Run Morning”. “Remember that I prefer short answers” can save a preference. Shortcuts support installed app launches, YouTube and opening a new thread in T3. They cannot execute arbitrary shell commands. T3 needs Accessibility and a visible New thread button.

A background request applies to a single model task. It works by control, label or menu without bringing the app forward, and it cannot click a bare point on the screen. While a task is running, click the overlapping windows beside Pause or say “Continue in the background”. The pill shows **Background** and Stop cancels what remains. This keeps the current task and its approvals. Use a single named app so Flick can keep targeting it when you switch windows. Opening an app or a window can still bring it forward. During a call, a paused task retains subsequent speech in the draft for review.

### Freeform drawing

With a board open and Freeform in front, try “Draw a sailboat.” The optional native pen path needs the Codex route, a vision model with structured output support, cu-core, Accessibility and Flick's automatic app-access setting. Only enable automatic access if you trust the provider with your apps. Otherwise Flick uses its usual computer-use route.

Flick sends a board screenshot to the configured provider for a stroke plan, validates the paths and draws with the foreground pointer. Keep the board visible and leave the pointer still during drawing. Switching boards or moving the mouse can interrupt a stroke. The before-and-after check looks for changed pixels along the paths, then requests a separate visual comparison. It can misjudge content. A partial result stays on the board so you can inspect it before retrying.

Run the canvas checks with `python3 -m unittest discover -s test -p ink_test.py`.

## Freefall components

Flick uses Freefall’s microphone watchdog, audio format selection, permission helpers and a restricted set of local browser commands. See [source and integration notes](ThirdParty/Freefall/README.md) and the [MIT licence](ThirdParty/Freefall/LICENSE). The app includes a copy of the licence. Model availability and usage limits depend on the connected account.

### Navigating several screens

Try “Open Settings, then Appearance, then Advanced” in an app that exposes those controls. Flick resolves each step from the current window, checks the new page or selected tab and discards old targets. It can also highlight a uniquely labelled control for “Where is the New Card button?” without a model request. This path needs automatic computer access, a supported navigation label and readable native controls. Unknown layouts still use the regular assistant. If a click cannot be verified, Flick stops before repeating it.

In a clearly marked practice room, Flick can wait for a visible join and change a chip count before resuming once. Local execution needs readable player names, bot count, old value, new selection and resume status. It stops when those details conflict or financial language appears. A custom canvas may expose none of these details. Use only practice games with no real stakes.

Run `python3 test/native_route.py` on the Mac to time a disposable AppKit window using the installed control engine. Pass one or more paths to `cu` to compare builds. This measures the engine and route logic, excluding speech, the provider and the chat interface. The fixture receives all clicks itself.

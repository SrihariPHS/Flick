<img src="Flick.png" width="88" alt="Flick app icon">

# Flick

Tell your computer what to do, by typing or by voice. Flick does the clicking and typing.

## Install

### Mac

[**Download Flick for Windows**](https://github.com/SrihariPHS/Flick/releases/download/windows-native-16/Flick-Windows-x64.exe) · [Windows guide](Windows/README.md)

1. Open the file you downloaded and choose **Install**. If Windows says it protected your PC, choose **More info**, then **Run anyway**. Windows says this about any app whose maker hasn’t bought a signing certificate.
2. Flick opens and gets itself ready. Press **Sign in with ChatGPT** and sign in using your browser.
3. Pick one of the examples and watch it work.

After that, open **Flick** from your desktop, or press **Ctrl+Alt+→** to type and **Ctrl+Alt+.** to talk.

To install from PowerShell instead, paste this. It checks the download before running it.

```powershell
irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-16/Windows/Install.ps1 | iex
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

Flick for Linux is the same pill: run `Linux/install.sh`, then open Flick. It needs Claude Code, GTK 3, AT-SPI and xdotool, and works on X11 so far. See [Flick for Linux](Linux/README.md).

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

From a checkout, `./build.sh` fetches what it needs, checks it, and leaves the app at `dist/Flick.app` or wherever `FLICK_DEST` says. `./install.sh` puts it in its place. It never touches a running Flick unless that is where you point it.

| Variable | For |
| --- | --- |
| `FLICK_DEST` | where the finished app goes |
| `FLICK_VERSION`, `FLICK_ID`, `FLICK_MACOS` | the version, bundle identifier and oldest macOS it is built for |
| `FLICK_SIGN` | the certificate to sign with, instead of `Flick Local Signing` or none |

You need macOS 26 or newer on Apple silicon, current Xcode Command Line Tools with the macOS 26 SDK or newer, CMake, and a signed-in Claude Code or Codex CLI in a standard Homebrew location or `~/.local/bin`.

```sh
./release.sh 1.0.0
```

Setup downloads the pinned transcribe-cpp-sys 0.6.0 source archive from crates.io, checks its SHA-256, builds it locally, then compiles and ad-hoc signs Flick. See the runtime's LICENSE and THIRD-PARTY-LICENSES.md in the extracted folder. Rebuild with `./build.sh` after changes. Quit Flick before replacing it. Set `FLICK_DEST` to choose another app path.

**Always sign with the same key.** macOS ties the permissions people gave Flick to the certificate it is signed with. A release signed with another one looks like another app, and everyone has to allow Flick again. `latest.txt` names the key as `mac-signer`, and `release.sh` stops if this Mac doesn’t have it. Export `Flick Local Signing` from Keychain Access, with its private key, and keep that file and its password somewhere safe. If it is ever lost, `./release.sh 1.0.0 --new-signer` starts again with a new one, and the guide walks people through allowing Flick once more.

`./release.sh 1.0.0 --build-only` builds and checks everything into `dist/` and publishes nothing.

## First run

- **⌘ →** opens the pill ready to type. Try “Open Calculator.” Press Return to send. The keyboard then goes back to your app.
- **⌘ .** starts or ends a voice call. Wait for Listening. Mute pauses microphone input. Use the pill to add a typed follow-up during a task.
- **⌘ ,** opens Settings while the pill has the keyboard.
- **Escape** closes the typing row, or hides the pill at rest. Use Stop to cancel work.

The first time, Flick fetches a small speech model (about 130 MB) in the background and tells you how far it is. You can type meanwhile. **Settings → Voice** offers a more accurate one (730 MB). Both are checked against fixed checksums, kept in `~/Library/Application Support/Flick/models` and used on your Mac.

If you turn a permission off later, Flick says so when it matters and shows the same guide again.

Claude works the Mac through `engine/cu3/`, a copy of [cu-core](https://github.com/SrihariPHS/cu-core) that runs inside the app and shares its Accessibility permission. It works behind your windows. Codex uses Codex's own computer use, which comes with the ChatGPT app and asks for its own permissions.

Simple navigation can run locally. During calls, “go back” uses screen context so Flick can choose an in-app control.

## Bring your own model

Flick uses your own sign-in and allowance. Choose Claude or Codex, the model and the speed in Settings. Claude needs a signed-in Claude Code CLI and offers Sonnet (the default), Opus and Haiku, always with fast mode off because that is billed separately. Codex needs a signed-in Codex CLI and lists the models your account offers. No model weights or subscription are included.

## What runs where

Swift handles hotkeys, local speech recognition, memory and plain launches. Everything else goes to `flick-agent` (`agent/`), a small program that keeps Claude or Codex warm and passes your request on.

A command that worked ends with a tick and no words. Questions get a short answer. Lookups happen in your own browser, in a tab that is closed again unless you touched it (with Claude; Codex leaves its tab).

Deleting, sending, posting, submitting and paying stop for Allow or Deny in the pill, even with automatic access on. With Claude the engine itself stops before such a button. Codex does not say which button it is about to press, so Flick reads the steps it is about to run and asks when a name, key or command in them calls for it. That is a weaker check: a button without a readable name can get through, and one harmless step can ask. Flick remembers some approvals, so long tasks keep going. These checks reduce risk, they do not remove it.

Speech recognition runs locally. Transcripts, attached content, relevant memory and computer-use observations can go to the selected provider. Local history and memory live in `~/Library/Application Support/Flick`. Private mode skips Flick's local history and memory. It does not change provider retention. Observe-only restricts the local Mac proxy to read operations. It is not an OS sandbox. Keep automatic approvals off unless you understand the scope. Avoid sensitive apps and unattended use.

## Development

`zsh test/agent-test.sh` checks the app's own logic, `python3 test/codex_asks_test.py` when Codex has to ask first, `zsh test/cu3-test.sh` the engine against a test app, and `zsh test/pill-test.sh` the pill (it moves the real mouse). None uses a model.

The app uses SwiftUI and AppKit. Start with `Flick.swift` for the panel and lifecycle, `Voice.swift` and `Parakeet.swift` for speech, `Quick.swift` for local app routing, and `agent/` for Claude and Codex. `AGENTS.md` has the map.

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

## Freefall components

Flick uses Freefall’s microphone watchdog, audio format selection, permission helpers. See [source and integration notes](ThirdParty/Freefall/README.md) and the [MIT licence](ThirdParty/Freefall/LICENSE). The app includes a copy of the licence. Model availability and usage limits depend on the connected account.

### Navigating several screens

Try “Open Settings, then Appearance, then Advanced” in an app that exposes those controls. Flick resolves each step from the current window, checks the new page or selected tab and discards old targets. It can also highlight a uniquely labelled control for “Where is the New Card button?” without a model request. This path needs automatic computer access, a supported navigation label and readable native controls. Unknown layouts still use the regular assistant. If a click cannot be verified, Flick stops before repeating it.

In a clearly marked practice room, Flick can wait for a visible join and change a chip count before resuming once. Local execution needs readable player names, bot count, old value, new selection and resume status. It stops when those details conflict or financial language appears. A custom canvas may expose none of these details. Use only practice games with no real stakes.

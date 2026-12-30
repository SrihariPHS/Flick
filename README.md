<img src="Flick.png" width="88" alt="Flick app icon">

# Flick

[**Download Flick Beta 3 for Mac**](https://github.com/SrihariPHS/Flick/releases/download/mac-beta-3/Flick-Mac-arm64.zip) · Apple silicon, macOS 27.2 or later

Extract the ZIP, quit the previous copy and move Flick.app to Applications. This build is locally signed and not notarized, so macOS may block it the first time. If it does, choose **Open Anyway** in **System Settings → Privacy & Security**. For AI tasks, install and sign in to the Codex CLI. See the Mac setup instructions below for speech models and permissions.

## Windows

[**Download Flick for Windows**](https://github.com/SrihariPHS/Flick/releases/download/windows-native-12/Flick-Windows-x64.exe) · [Windows guide](Windows/README.md)

1. Open the file you downloaded and choose **Install**. If Windows says it protected your PC, choose **More info**, then **Run anyway**. Windows says this about any app whose maker hasn’t bought a signing certificate.
2. Flick opens and gets itself ready. Press **Sign in with ChatGPT** and sign in using your browser.
3. Pick one of the examples and watch it work.

After that, open **Flick** from your desktop, or press **Ctrl+Alt+→** to type and **Ctrl+Alt+.** to talk.

To install from PowerShell instead, paste this. It checks the download before running it.

```powershell
irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-12/Windows/Install.ps1 | iex
```

Needs 64-bit Windows 10 or 11, 700 MB of free space and a ChatGPT account. Remove it in **Settings → Apps → Installed apps**.

## Mac

Flick is a small voice and text companion for controlling your Mac. Start a call, ask it to do something, and keep talking while it works. Everything happens in one floating pill. You ask, watch, talk, read, approve and follow up there. Settings has its own box.

- During a call or task, click the **keyboard** or the status text to type to Flick. Press Return to send. You can type while muted.
- While a task runs the pill says **Working…** and keeps its size. Pause and Stop stay within reach.
- The pill stays until you dismiss it. **Esc** or **×** closes the typing row over a task or a call, and hides the pill at rest. Your draft is kept.
- The **paperclip** adds files, screenshots, selected text, clipboard contents or the current app. Its menu also offers background work.
- Click **＋** beside the pill or press **⌥⌘.** to open another Flick. Up to five can share the row. Click a compact pill’s coloured mark to switch back. Calls mute when you leave them and resume when you return, unless you muted them yourself. The red button ends that call without stopping its task.
- Ask “Show me where” or “Explain this screen” for numbered notes. Click a highlighted target to clear its note, or say “Clear annotations” to dismiss them all.
- Right-click the pill for new chat, recent requests, steps, call options, its position, Settings and Hide.
- Drag the pill by its words or its top edge. Double-click the top edge to put it back.

This is experimental software that can interact with real apps. Expect recognition errors, slow turns and occasional incorrect success reports. Start with reversible tasks and check the result yourself.

## Fast navigation and pointing

- Say “scroll down”, “zoom in”, “next tab”, “reset zoom” or “find on this page”. Short, complete navigation requests can finish recognition after ten quiet audio blocks (320 ms). Longer instructions and consequential actions retain more time for corrections.
- Say “show my cursor” or double-snap during a call to highlight the pointer. The experimental detector listens for two sharp sounds about 0.2 to 0.7 seconds apart. Similar sounds can trigger it. It only highlights the cursor. It cannot approve, click or send.
- Hover over a button and ask “What is this button?” Flick checks the front app’s accessibility label locally when computer use is enabled. Keep the pointer still. “Hide highlight” clears the ring.
- Direct navigation reports dispatched input. It cannot always verify that the receiving app responded. The native test harness measures event preparation and the call preview checks delivery inside an isolated process.

## Local call build

Use `~/Applications/Flick.app` for daily use. Older development builds can register the same app name and shortcuts. Quit any other copy of Flick before opening it so the global shortcut belongs to just one process. To build locally with the prepared speech runtime, run `FLICK_DEST="$PWD/dist/Flick.app" ./build.sh`.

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

The speaker model checks phrases locally alongside transcription. It filters strong mismatches. Very short, late and uncertain samples pass through normal speech checks. It cannot separate two simultaneous voices or authenticate the user. Accepted words still follow Flick’s usual provider settings. The first source build downloads a checksum-pinned Apple Silicon sherpa-onnx runtime and CAMPPlus model. Later builds reuse the local cache.

### Using Flick in Nook

Turn on Flick in Nook and approve the connection in Flick. Nook can then display requests, drafts, transcripts, answers and approval prompts, including during private sessions. Flick still runs the call and controls the Mac. The same shortcuts work in the notch. Disconnect Nook or turn off **Show Flick in Nook’s notch** in Flick’s Settings to return to the standalone interface.

The local connection uses a private Unix socket. Flick checks the peer’s code signature and saves the approved signing requirement. Each action approval must match the currently displayed request.

## Public release installer

```sh
curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash
```

The script builds Flick on your Mac from this repository, so there is no downloaded app for macOS to block, and it needs no sudo. It installs the Xcode Command Line Tools if they are missing, downloads the speech models at pinned checksums into `~/Library/Application Support/Flick/models` (or reuses Handy's copies), and installs `~/Applications/Flick.app`. Add `bash -s -- --small-speech` for only the 110M speech model, `--no-open` to build without opening Flick, or `--uninstall` to remove it. You approve Accessibility and the microphone yourself inside Flick.

## Build from source

You need macOS 26 or newer on Apple silicon, current Xcode Command Line Tools with the macOS 26 SDK or newer, CMake, and a signed-in Claude Code or Codex CLI in a standard Homebrew location or `~/.local/bin`.

```sh
git clone https://github.com/SrihariPHS/Flick.git
cd Flick
./setup.sh
open ~/Applications/Flick.app
```

Setup downloads the pinned transcribe-cpp-sys 0.4.2 source archive from crates.io, checks its SHA-256, builds it locally, then compiles and ad-hoc signs Flick. See the runtime's LICENSE and THIRD-PARTY-LICENSES.md in the extracted folder. Rebuild with `./build.sh` after changes. Quit Flick before replacing it. Set `FLICK_DEST` to choose another app path.

Drag the grip along the top of the pill to move it. Flick remembers its position per display. Double-click the grip to reset it.

## First run

- **⌘ →** opens the pill ready to type. Try “Open Calculator.” Press Return to send. The keyboard then goes back to your app.
- **⌘ .** starts or ends a voice call. Wait for Listening. Mute pauses microphone input. Use the pill to add a typed follow-up during a task.
- **⌘ ,** opens Settings while the pill has the keyboard.
- **Escape** closes the typing row, or hides the pill at rest. Use Stop to cancel work.

On first microphone use, Flick reuses compatible local Parakeet and Silero files from Flick or Handy. If neither Parakeet model is available, Flick downloads the 110M model (about 130 MB) and checks its SHA-256 before use. A missing Silero detector is restored independently. Keep an internet connection during setup. Later calls transcribe locally. The full installer also includes the larger 0.6B model.

Grant microphone permission for calls and Accessibility for window control in System Settings → Privacy & Security. Your computer-use provider may also request screen recording or app-specific access. Rebuilding an ad-hoc signed app can require granting access again. To keep permissions across builds, create a code-signing certificate named `Flick Local Signing` in Keychain Access (Certificate Assistant, Create a Certificate, type Code Signing). `build.sh` uses it when present.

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

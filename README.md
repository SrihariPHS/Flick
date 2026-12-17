<img src="Flick.png" width="88" alt="Flick app icon">

# Flick

**Very early developer preview · macOS · Apple silicon**

Flick is a small voice and text companion for controlling your Mac. Start a call, ask it to do something, and keep talking while it works. A floating pill shows progress and lets you add context, pause or stop. Replies appear as text.

This is experimental software that can interact with real apps. Expect recognition errors, slow turns and occasional incorrect success reports. Start with reversible tasks and check the result yourself.

## Install with one command

```sh
curl -fsSL https://raw.githubusercontent.com/SrihariPHS/Flick/main/install.sh | bash
```

The script builds Flick on your Mac from this repository, so there is no downloaded app for macOS to block, and it needs no sudo. It installs the Xcode Command Line Tools if they are missing, downloads the speech models at pinned checksums into `~/Library/Application Support/Flick/models` (or reuses Handy's copies), and installs `~/Applications/Flick.app`. Add `bash -s -- --small-speech` for only the 110M speech model, `--no-open` to build without opening Flick, or `--uninstall` to remove it. You approve Accessibility and the microphone yourself inside Flick.

## Build from source

You need macOS 26 or newer on Apple silicon, current Xcode Command Line Tools with the macOS 26 SDK or newer, CMake, and a signed-in Codex CLI. The bridge runs with `/usr/bin/python3`. Install the CLI in a standard Homebrew location or `~/.local/bin`. Your account and model need access to computer-use tools for desktop actions.

```sh
git clone https://github.com/SrihariPHS/Flick.git
cd Flick
./setup.sh
open ~/Applications/Flick.app
```

Setup downloads the pinned transcribe-cpp-sys 0.4.2 source archive from crates.io, checks its SHA-256, builds it locally, then compiles and ad-hoc signs Flick. See the runtime's LICENSE and THIRD-PARTY-LICENSES.md in the extracted folder. Rebuild with `./build.sh` after Swift or bridge changes. Quit Flick before replacing it. Set `FLICK_DEST` to choose another app path.

Drag the grip along the top of the typing box to move it. Flick remembers its position per display. Double-click the grip to reset it.

## First run

- **⌘ →** opens the text composer. Try “Open Calculator.”
- **⌘ .** starts or ends a voice call. Wait for Listening. Mute pauses microphone input. Use the pill to add a typed follow-up during a task.
- **Escape** dismisses the composer. Use Stop to cancel work.

For voice, install Handy at `/Applications/Handy.app` and download Parakeet Unified English 0.6B Q8_0 or Parakeet TDT-CTC 110M Q8_0 in Handy. Flick reads the GGUF from Handy's Hugging Face cache and Silero VAD v6.2 from Handy's app bundle. Select the matching model in Flick. These paths are version-dependent. Text works without Handy.

Grant microphone permission for calls and Accessibility for window control in System Settings → Privacy & Security. Your computer-use provider may also request screen recording or app-specific access. Rebuilding an ad-hoc signed app can require granting access again. To keep permissions across builds, create a code-signing certificate named `Flick Local Signing` in Keychain Access (Certificate Assistant, Create a Certificate, type Code Signing). `build.sh` uses it when present.

Flick includes its own copy of the cu-core controls (`engine/`), which run inside the app and share its Accessibility permission. If Flick is not yet approved, it falls back to a separately installed `cu`.

Navigation such as “scroll down”, “go back”, “next tab”, “zoom in” and “again” runs at once without a model.

## Bring your own model

Flick uses your own CLI sign-in and usage allowance. It starts Codex app-server and inherits the CLI's default model. No model weights, credentials or subscription are included. To override the model, create `~/Library/Application Support/Flick/models.json` and restart Flick. For example, if your account supports these settings,

```json
{
  "model": "gpt-6-luna",
  "serviceTier": "priority",
  "claude": "sonnet"
}
```

All keys are optional. Remove unsupported tier or model settings. You can also choose the agent, model and speed in Flick's settings. Those choices take priority over the file. The Codex menu lists the models your own account offers, with a Normal or Fast switch. Claude offers Sonnet, Opus and Haiku and needs a signed-in Claude CLI. Flick always runs Claude with fast mode off, because that is billed separately from a plan. Codex is still required to initialize the bridge. Arbitrary HTTP endpoints are not supported.

## What runs where

Swift handles hotkeys, local speech recognition, memory, app launches and quit requests. Model-driven Mac actions require a compatible `cu` executable with MCP support. Flick uses a local foreground guard with both Codex and Claude. It disables alternate computer-use routes in its own Codex process. This leaves the global provider configuration unchanged.

Flick brings the app forward and checks its visible window before each control step. Closing, opening or switching a window inside the same app pauses a batch, reports the measured change and continues from fresh state. Another app coming to the front stops it. A new inspection can bring the target back. A focus change during a single dispatched step cannot undo that step. For a one-request exception, start with “In the background, …”. Some operations still require a visible window. The exception does not carry over to the next request.

Final speech and typed requests share the same dispatcher. Partial transcripts may warm the installed app index. Exact launches, saved site favourites and shortcuts can run locally. The normal tool-using turn returns both the answer and structured task details. Freeform can require a separate routing step before capturing the board. Window placement checks final geometry. A read with an exact supporting excerpt can be labelled Observed. Changes and ambiguous results still use a separate evidence check. Reversible tasks can try different approaches while the observed state changes, with a limit of six recovery turns. Missing evidence after a successful action allows a read-only check. A result whose wording was already on screen counts only when it sits on a line that is new since the request began, such as a status that flips from Not complete to Complete. A failure message or a negation that contains the same words, a line where only numbers changed, and unrelated new lines never count. Uncertain writes are never automatically replayed.

Try “Open X”, then “Save that in Safari as a favourite”. Once Flick confirms the save, “Open X” can dispatch directly to Safari without a model call. The browser may still need time to launch and load the page. Favourites store an HTTPS host, browser and spoken name. They do not store page paths, credentials or arbitrary commands. To change a favourite, teach the new browser for the same site. Forget it in Memory.

Opening the composer can warm the provider and the guarded control connection. For an instruction that names no other app, a request with a pointing word (such as this, that or it), or a short follow-up, with automatic computer access enabled, Flick may send a bounded accessibility read of the foreground window with the request. It also names the control under your pointer and any text you have selected, so “close this one” or “fix this” needs no description. If that spot has no readable label, it may attach a picture of the window. Password fields are never read. Plain questions do not send the screen. Turn off pointer location in Controls to stop sending it. It skips this prefetch for attachments, review, background work and drawing. A changed window invalidates the read. Prefetch never counts as evidence that an action succeeded. The verifier uses a separate ephemeral thread on the running provider.

Requests start in a fast lane (`live.py`, with `claude_lane.py` for Claude). The model streams short commands, and Flick runs each one as soon as it arrives, so the first click can land while the rest of the plan is still being written. Risky steps and Return always run alone. A task counts as done when the result appears on screen or a window measurably changes. If the fast lane gets stuck, it hands what it has learned to the slower, more thorough lane described below. A brief outline marks the control Flick is about to use. The newest request comes first, and earlier work that is still wanted follows. During a call, Flick holds its next step while you are speaking and replaces the remaining plan when you correct it. It also waits for a gap in your typing before it types.

Each new model request starts with fresh provider context. When a request names an installed application, Flick filters prior turns by application, uses the matching context for both execution and verification, and checks tool targets against the named apps and their aliases. Changing the named apps mid-turn interrupts the old worker. A request without an app name can still use conversational context. Matching uses whole names, so ordinary words that are also app names can be ambiguous. Name all required apps for cross-app work.

Flick acts by default. If a reply asks a question, or claims an action when no tool ran, the host sends one continuation to look, act or decide. Deleting, discarding and paying always pause for Allow or Deny in the pill, even with automatic access on. Sending pauses too unless your request asked for it. Asking for a draft is not asking to send. Each Allow covers one step. During a call you can say “allow” or “deny” once the prompt is showing. If Claude falls back to the thorough lane, that lane has no prompt, so it stops and asks in text instead. The check works on visible English labels and common keys, so it can miss an unlabelled control.

Opening a site switches to a browser window already showing that page. Background tabs are not searched. “Open settings” works when one installed app's name ends that way.

Flick checks early requests for help against the original objective and recent tool observations. When a safe approach remains, it carries the unfinished work and prior attempts into the next turn. A foreground action returns fresh state from the same window. The bridge stops on lost focus, denial, unresolved side effects, repeated attempts without progress, or the recovery limit. For protected tasks, automatic preparation is limited to inspection, app activation and list selection. These checks use model judgement and can miss a possible approach.

Flick learns from requests made through Flick. It does not monitor unrelated work. It considers up to seven choices per task and scope over 60 days, requiring at least three verified votes and a two-thirds majority. A general browser default requires choices across different sites. Explicit preferences take priority over inferred ones. A one-off instruction overrides both for that request. Private sessions skip learning and replay. Model calls may take tens of seconds and use your provider allowance.

Speech recognition runs locally. Transcripts, attached content, relevant memory and computer-use observations can go to the selected provider. Local history and memory live in `~/Library/Application Support/Flick`. Private mode skips Flick's local history and memory. It does not change provider retention. Observe-only restricts the local Mac proxy to read operations. It is not an OS sandbox. Keep automatic approvals off unless you understand the scope. Avoid sensitive apps and unattended use.

## Development

Run `zsh test/agent-test.sh` and `python3 -m unittest discover -s test -p '*_test.py'` for local regressions. Opt-in live tests use your provider account or desktop. `python3 test/live_simulator.py` runs the bridge against a simulated timeline whose first control fails, with an unrelated task in front. It checks the final state independently. `python3 test/live_recovery.py` evaluates early handoffs with synthetic screen descriptions. `python3 test/live_desktop.py` runs short, vague and misspelled requests on a simulated multi-window desktop and checks the final state. None of these drives real apps. `python3 test/live_switch.py` checks a switch to a named app without a matching goal and declines desktop access. `python3 test/live_intent.py` evaluates interpretations without dispatching actions. `python3 test/live_bridge.py` observes running apps. Swift flags `--teach`, `--launch` and `--desktop` exercise isolated memory, Calculator and a two-window layout respectively. The latter tests require the fixture apps to be closed, change focus and close the apps they launched. None tests microphone transcription.

The app uses SwiftUI and AppKit. Start with `Flick.swift` for the panel and lifecycle, `Voice.swift` and `Parakeet.swift` for speech, `Quick.swift` for local app routing, and `bridge.py` for provider integration.

MIT licensed. External tools, models and dependencies retain their own terms.

### Continuous voice calls

Press **⌘ .** and wait for Listening. Say “Open Safari”, then “YouTube”. A known site or saved favourite can join an in-progress browser launch. For up to 12 seconds after launch, a bare destination can also use that browser while it stays in front. Say a full request if you switch apps.

Keep talking during model work. Flick steers the active Codex turn when possible and groups waiting fragments in spoken order when the provider is busy. Claude takes new speech straight away too. If the provider explicitly rejects an update as the turn ends, Flick carries the voice input into the following turn. Stop cancels queued speech. Mute clears the browser context. Only final transcripts can trigger actions.

### Replies and memory

Calls stay quiet after routine commands. Direct questions, requests for an explanation, incomplete work and blockers can expand a text reply below the controls while listening continues. Say “Repeat that” to see the last answer. Flick uses local wording checks, so indirect questions can be missed. Pin a reply to keep it visible, or collapse it with the chevron. The brain button opens Memory. Search by wording, app or project. “Included in last request” shows what Flick supplied as context during this session. It cannot prove the model followed a preference. Verified window methods appear separately.

### Saved shortcuts

In Memory, choose Note or Procedure for reference text. Choose Shortcut for an executable sequence. Give it a name, choose an app, project or Everywhere, and enter up to six launch commands joined by “and”. You can edit or forget shortcuts in the list. Only explicitly named shortcuts respond to “Run [name]”. Reusing a name in the same scope replaces its steps. Private mode disables saved shortcuts.

Try “Save shortcut called Morning to open Safari and open YouTube”, then “Run Morning”. “Remember that I prefer short answers” can save a preference. Shortcuts support installed app launches, YouTube and opening a new thread in T3. They cannot execute arbitrary shell commands. T3 needs Accessibility and a visible New thread button.

A background request applies to a single model task. It works by control, label or menu without bringing the app forward, and it cannot click a bare point on the screen. The pill displays Background and Stop cancels remaining work. Opening an app or a window can still bring it forward. During a call, a paused task retains subsequent speech for review without opening the large composer.

### Freeform drawing

With a board open and Freeform in front, try “Draw a sailboat.” The optional native pen path needs the Codex route, a vision model with structured output support, cu-core, Accessibility and Flick's automatic app-access setting. Only enable automatic access if you trust the provider with your apps. Otherwise Flick uses its usual computer-use route.

Flick sends a board screenshot to the configured provider for a stroke plan, validates the paths and draws with the foreground pointer. Keep the board visible and leave the pointer still during drawing. Switching boards or moving the mouse can interrupt a stroke. The before-and-after check looks for changed pixels along the paths, then requests a separate visual comparison. It can misjudge content. A partial result stays on the board so you can inspect it before retrying.

Run the canvas checks with `python3 -m unittest discover -s test -p ink_test.py`.

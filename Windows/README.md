# Flick for Windows

A native port of the Mac app: Rust on Win32, Direct2D and Windows composition, with real
Acrylic-style backdrop blur. One self-installing exe of a few MB, with no runtime to install.

## Install

For Windows x64, paste this into PowerShell. The script checks the downloaded exe against
the release SHA-256 before launching setup and checks the installed copy again.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-6/Windows/Install.ps1)))
```

You can also install from the release.

1. Download the [x64 app](https://github.com/SrihariPHS/Flick/releases/download/windows-native-6/Flick-Windows-x64.exe).
2. Run it. Flick installs for you only, in `%LOCALAPPDATA%\Programs\Flick`, with no
   administrator rights. It adds a Start menu entry, an entry in Settings → Apps →
   Installed apps, and a start at sign-in (you can turn that off in Settings).
3. Run a newer exe to update. It checks the new copy starts before replacing the old one,
   and keeps your installed Flick if anything fails.

The exe is unsigned, so SmartScreen shows "Windows protected your PC". Choose **More info →
Run anyway** only if the SHA-256 of your download matches the `.sha256` file on the release:

```powershell
Get-FileHash .\Flick-Windows-x64.exe -Algorithm SHA256
```

A matching checksum proves the file is the one on GitHub. It doesn't prove who built it.

## Use

Flick is one pill. You ask, watch, talk, read, approve and follow up in it. A separate box
holds the settings.

- **Ctrl+Alt+→** opens the pill ready to type (Ctrl+Alt+F if another app owns that shortcut).
  Press Enter to send. The keyboard then goes back to the app you were in.
- **Ctrl+Alt+.** starts or ends a call.
- During a call or task, click the **keyboard** or the status text to type to Flick. Press Enter to send. You can type while muted.
- While a task runs the pill says **Working…** and keeps its size. Pause and Stop stay within reach.
- The pill stays until you dismiss it. **Esc** or **×** closes the typing row over a task or a
  call, and hides the pill at rest. Your draft is kept.
- **＋** adds the clipboard, a text file or the app in front, or runs the request in the background.
- Right-click the pill for a new chat, call options, its position, **Settings** (Ctrl+,) and Hide.
- Drag the pill by its words or its top edge. Double-click the top edge to put it back.
- Flick also lives in the notification area, where you can quit it.

On first launch, choose **Get Codex** to install the [Codex CLI](https://github.com/openai/codex)
through WinGet, then **Sign in** and finish in your browser. You can also install it separately.
If you have already installed and signed in to the native Claude CLI, you can choose it in
**Settings → Agent → Model**. Flick finds
`codex.exe` on your PATH, in npm's global folder or in WinGet's links.

In setup, choose **Change** next to speech. **On this PC** uses the Windows desktop speech
engine and requires an installed speech language. It never switches to online recognition
on failure. **Online** (the default) sends audio to Microsoft and needs **Settings →
Privacy & security → Speech → Online speech recognition**. Both need microphone access
for desktop apps. Transcribed requests still go to your selected agent for AI tasks.
Switch later in **Settings → Voice → Local dictation** between calls.

## Voice filter

Optional on x64. Run this in PowerShell, then open **Settings → Voice → Learn voice**
and speak for seven seconds. Use **Forget** there to delete your profile.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-6/Windows/VoicePack.ps1)))
```

This downloads a pinned sherpa-onnx runtime and CAMPPlus model. The speaker profile
stays in `%LOCALAPPDATA%\Flick\Voice`. Matching can make mistakes. It cannot verify
identity. Choosing online speech still sends call audio to Microsoft for transcription.

## While you work

- Choose **＋ → Run in the background** to limit the next request to background actions, then
  name an open app. During a task, click the overlapping windows beside Pause or say
  “Continue in the background”. Flick keeps the current turn and approvals. Background
  work uses named controls in open apps. Screen clicks, raw typing and opening windows
  require foreground access.
- Say “Remember that …” to save a preference. **Settings → Memory** shows and forgets notes.
- Try “Save shortcut called Morning to open Notepad and open YouTube”, then “Run Morning”.
  Review the launches before opening them. Select a shortcut in Memory to edit it.
  Each shortcut supports up to six exact Start menu app names or YouTube.
- Ask for facts, such as “Find me a quiet walk near a station”. With Codex, Flick searches
  the web directly and names its source. Say “open” when you want the site itself.
- Ask for a drawing in Paint or Excalidraw. Flick compares the picture before and after
  each stroke, so it knows when one drew nothing.
- Give files by their path: “Open C:\Users\Sam\plan.md in Notepad” or “save this as Plum in my
  Work folder”. Ask for “rename a.txt to notes.txt” with the folder open in File Explorer.
  The ending stays right even when Windows hides it, and Ctrl+Z takes the rename back.
  Flick won't open a file that would run, such as a program, a script or an installer.
- If your allowance runs out, the request is kept. Press Play or say “resume” later.
- Try “What is this button?” while pointing at a control, or “Show my cursor”.
- Use **Settings → General → Set up Flick** to reopen the welcome screen.

## What Flick can do on your PC

Flick reads windows through UI Automation, types and clicks with ordinary input, and can
take a screenshot when asked. It asks before it opens or uses an app, and before a step
that sends, posts, submits, deletes or buys something. It never reads password fields.
Results say what Flick actually saw change. When it can't confirm something you still get
its answer, followed by the part it couldn't confirm.

Flick remembers what you allow, so long tasks keep going:

- **Opening or using an app**, and **sending, posting or submitting** in an app: after you
  choose Always allow (or say "allow", or "send it" for a send), Flick does that in that
  app without asking again.
- **Deleting or buying**: an Allow covers the rest of that task only. The next task asks
  again.
- A “Yes”, “OK” or “Replace” that answers a question about deleting or replacing something
  asks every time.
- Betting, uninstalling, formatting, resetting, shutting down, closing without saving, cancelling
  a plan and turning off protection ask every time. So does a send you didn't ask for, such
  as one in a task that said "draft, don't send".
- Private mode neither uses nor saves approvals. **Settings → Agent → Forget approvals**
  clears them all.

During a call, say "mute", "unmute", "stop", "pause", "resume", "repeat that", "allow"
(or "send it" for a send), "deny" or "hang up". A spoken answer only counts for the prompt
that was on screen when you started speaking. Nothing said after you hang up or while you're muted does anything, apart
from "unmute" when "Unmute by voice" is on. With that setting off, muting releases the
microphone.

## Uninstall

Use Settings → Apps → Installed apps → Flick → Uninstall, or Uninstall in Flick's menu. You
can choose to delete your settings too.

## Nook

Flick can show itself in Nook over a named pipe that only
your own account can open. See [NOOK-LINK.md](NOOK-LINK.md) for the protocol.

## Build

```sh
cargo test                                   # the shared logic, on any OS
cargo check --target x86_64-pc-windows-msvc  # type-check the Windows code
```

Real builds and the end-to-end run happen on GitHub Actions (`.github/workflows/windows.yml`)
on x64 and arm64 runners. `ci/drive.ps1` installs the exe, drives it with real keyboard and
mouse input against a fake Codex, takes screenshots in both themes and checks every step.

# Flick for Windows

A native port of the Mac app: Rust on Win32, Direct2D and Windows composition, with real
Acrylic-style backdrop blur. One self-installing exe of a few MB, with no runtime to install.

## Install

Press **Start**, type `PowerShell`, press Enter, then paste this and press Enter:

```powershell
irm https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/Install.ps1 | iex
```

It works in the PowerShell every PC comes with, picks the version for your processor, and needs no administrator. Then:

1. Flick opens and gets itself ready.
2. Press **Sign in with ChatGPT** and finish in your browser. Flick notices when you're done.
3. If Windows has the microphone off, press **Open microphone settings**. A bar beside Settings names the switch to turn
   on. Flick sees it change, closes Settings and carries on. You can choose **Not now, I'll type** instead.
4. Pick an example and watch Flick do it.

Close it halfway and it carries on from there the next time. You'll find Flick on your desktop and in the Start menu, and
on the taskbar while it's open. It starts there when you sign in to Windows, and you can turn that off in Settings.

**To update,** paste the same line again. Your settings and sign-in are kept, and so is your installed copy if anything goes
wrong.

### Going back

If an update doesn't suit you, this puts back the Flick you had before it. Your settings stay. The install line above returns to the newest.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/Install.ps1))) -Previous
```

### Without PowerShell

Download [Flick for Windows (x64)](https://github.com/SrihariPHS/Flick/releases/download/windows-native-7/Flick-Windows-x64.exe), open
it and choose **Install**. The line above is easier: Flick isn't signed with a paid certificate, so Edge and Windows warn about
the file, and the line doesn't bring that up.

That file is for PCs with an Intel or AMD processor, which is most of them. Not sure? Look in **Settings → System → About →
System type**. If it says ARM, take `Flick-Windows-arm64.exe` from the [latest release](https://github.com/SrihariPHS/Flick/releases/latest)
instead.

A warning about an unsigned app is worth taking seriously. To be sure you have the file this project published, open PowerShell in
your Downloads folder, run `Get-FileHash .\Flick-Windows-x64.exe` and compare the result with the `.sha256` file beside it in the release.
If they differ, delete the file.

- **Edge says it isn't commonly downloaded:** open **Downloads** at the top right and point at the file. Press **⋯**, then
  **Keep**. Press the small arrow beside **Delete**, then **Keep anyway**, then **Open file**.
- **Windows says it protected your PC:** press **More info**, then **Run anyway**.

### If Windows won't open it

Some new Windows 11 PCs have **Smart App Control** on. It only opens apps Microsoft already knows, and there is no way to
allow a single one, so Flick can't run there while it is on. The line says so and changes nothing.

### What is checked

The line checks the download against the SHA-256 in [latest.txt](../latest.txt) before running it, and the installed copy
after. That shows the file is the one this project published. It doesn't prove who built it.

### What setup fetches

Flick works through OpenAI's Codex. If this PC doesn't have it, Flick downloads OpenAI's own release (77 MB, about 310 MB
once unpacked) into `%LOCALAPPDATA%\Flick\codex`, checks it against a fixed SHA-256 and uses only that version. Uninstalling
removes it. If you have the Claude CLI and are signed in to it, setup offers **Use Claude instead**.

For files, papers, saved details and things you teach it, Flick also fetches Python from python.org and PDFium, about 15 MB, into
`%LOCALAPPDATA%\Flick`, each checked against a fixed SHA-256. It happens quietly once setup is done, and only Flick uses them.
Their licences are in those folders.

Background desktop work uses cu-core's `cu.exe` and refuses to run when it is
missing or stops. The current test build is Windows ARM64 from cu-core commit
`288f7e4`, SHA-256
`a42b40c2a6301c1e86e992df95070f4d79f5bc9a18e3bd4d37253095747da28d`. There is
no release of cu-core yet, so this repository does not carry the binary. For a
local test, set `FLICK_CU_EXE` to the executable. A release must publish pinned
x64 and ARM64 `cu.exe` files, verify each file before installation, place the
matching one beside `Flick.exe`, and update the installer, uninstall path and
release checks together.

## Use

Flick is one pill. You ask, watch, talk, read, approve and follow up in it. A separate box
holds the settings.

A job ends without words: once Flick has confirmed it, the pill becomes a tick for a moment and
goes. A question is answered in the pill. Anything that failed, could not be confirmed or can be
undone stays on screen.

- Opening Flick (Start, the desktop, or its taskbar button) brings the pill, ready to type. **Settings** (the gear beside
  the microphone) stands out for five seconds and then goes quiet. There is no other window.
- **Ctrl+Alt+→** opens the pill ready to type (Ctrl+Alt+F if another app owns that shortcut).
  Press Enter to send. The keyboard then goes back to the app you were in.
- **Ctrl+Alt+.** starts or ends a call.
- During a call or task, click the **keyboard** or the status text to type to Flick. Press Enter to send. You can type while muted.
- While a task runs the pill says **Working…** and keeps its size. Pause and Stop stay within reach.
- The pill stays until you dismiss it, except after a job it has confirmed, when it goes by itself. **Esc** or **×** closes the typing row over a task or a
  call, and hides the pill at rest. Your draft is kept.
- **＋** adds the clipboard, a text file or the app in front, or runs the request in the background.
- Right-click the pill for a new chat, call options, its position, **Settings** (Ctrl+,), Hide, setting up, uninstalling and Quit.
- Drag the pill by its words or its top edge. Double-click the top edge to put it back.
- To quit, choose **Quit Flick** in that menu, or **Close window** on the taskbar button. During a task or a call, closing from
  the taskbar is ignored, and the work carries on.

Calls use Windows' online speech when you have it turned on, which sends call audio to Microsoft. It is off on a new PC, and
then Flick listens with the speech that is on the PC instead. It never switches from local to online by itself. Requests
still go to your assistant. Switch later in **Settings → Voice → Local dictation** between calls.

## Voice filter

Optional on x64. Run this in PowerShell, then open **Settings → Voice → Learn voice**
and speak for seven seconds. Use **Forget** there to delete your profile.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/VoicePack.ps1)))
```

This downloads a pinned sherpa-onnx runtime and CAMPPlus model. The speaker profile
stays in `%LOCALAPPDATA%\Flick\Voice`. Matching can make mistakes. It cannot verify
identity. Choosing online speech still sends call audio to Microsoft for transcription.

## Several at once

- Press **Ctrl+T**, choose **＋** beside the pill or say “new Flick”. Up to five sit in a row, each with its own chat, task and call.
- Click a waiting one to open it, press **Ctrl+1** to **Ctrl+5**, or say “switch to the first Flick”. **Ctrl+W** closes the open one.
- Their work carries on. A call mutes when you leave it and comes back as you left it.
- They share one screen, so one waits while another is using it. Background tasks don't have to wait.

## When something isn't working

- Say it the way it bothers you: “there's no sound”, “it won't print”, “why is this so slow”. Flick asks Windows first
  (network, storage, sound, printer, updates, speed), then says the cause in a sentence.
- Looking changes nothing and needs no administrator. A mute or a wrong speaker it puts right in Settings and checks again.
  It asks before a restart, and before cancelling documents or deleting anything. What Windows won't tell is said to be unchecked.

## Notes on the screen

- Ask “show me how this works”, “explain this chart” or “provide overlays” and Flick numbers the things it's talking about.
- Point at a number to read its note. Click it to keep the note open, then step through with the arrows or by saying
  “next note” or “show note 3”. Ask “explain 3 more” and that note gets the detail.
- The notes follow what they explain when it scrolls or moves, and hide while it's covered. Say “clear the numbers”
  or press **Clear** when you're done.

## Files, papers and forms

- “Tidy my Downloads”, “find the rates notice”, “put these photos in one folder”. Press **Undo** on the pill, or say “undo”, to
  take back the last thing it did to your files. It shows you the names and asks before anything goes to the Recycle Bin.
- “What does this letter say?” works on PDFs, Word files, scans and photos. It can fill in a PDF form as a new copy, and join
  papers into one PDF.
- When a form needs something of yours, such as your phone number, a private card asks for it in the pill. It is encrypted on
  this PC, and no AI is sent it: the AI writes a name such as “your phone”, and Flick puts the real one in at the last moment.
  Say “forget my saved details” to remove them.

## Being shown, and showing it

- Ask “how do I…” or “show me how”. Flick outlines the first thing to press, waits while you do it, then shows the next. Press
  **Do it for me** to hand over the rest, or **Stop**.
- Say “let me show you how I do this”, do it once, then press **Done**. Flick keeps the names of what you pressed and what the
  fields held, never passwords. Ask for it by name later.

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
take a screenshot when asked. Setting it up lets it use your apps. It asks before a step
that deletes or buys something, or that sends what you didn't ask it to send. It never reads password fields.
Results say what Flick actually saw change. When it can't confirm something you still get
its answer, followed by the part it couldn't confirm.

Flick remembers what you allow, so long tasks keep going:

- **Using an app** asks nothing, unless you turn off **Settings → Agent → Allow access to all apps**. Then it is one question, which covers opening it, reading it and working in it. That, and **sending, posting or submitting** in an app: after you
  choose Always allow (or say "allow", or "send it" for a send), Flick does that in that
  app without asking again.
- **What you asked to send** goes without a question while access to all apps is on, once a second check of the screen agrees it is
  what you asked for. If that check couldn't be made, Flick asks.
- **Removing** asks nothing while access to all apps is on if you asked for it and one thing fits,
  it is text you can undo, it goes to the Recycle Bin, or the screen offers Undo.
- **Buying, or deleting for good**: an Allow covers the rest of that task only. The next task asks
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
your own account can open. With **Flick** on in Nook, opening Flick brings it out of Nook's
island and starts Nook if it's closed, so there is only ever one pill. If Nook isn't there or
doesn't answer, Flick opens as usual. See [NOOK-LINK.md](NOOK-LINK.md) for the protocol.

## Build

```sh
cargo test                                   # the shared logic, on any OS
cargo check --target x86_64-pc-windows-msvc  # type-check the Windows code
```

Real builds and the end-to-end run happen on GitHub Actions (`.github/workflows/windows.yml`)
on x64 and arm64 PCs. `ci/setup.ps1` pastes the install line into Windows PowerShell 5.1 and PowerShell 7, goes through
setup with the pointer, the keyboard and what a screen reader uses, updates and uninstalls. `ci/drive.ps1` covers everyday
use with real keyboard and mouse input against a fake Codex, and `ci/calls.ps1` covers calls, the light theme, the link to
Nook and leaving. `ci/skills.ps1` covers files with Undo, reading a letter, private details, guides and learning. They run at the same time on PCs of their own, and take screenshots in both themes.

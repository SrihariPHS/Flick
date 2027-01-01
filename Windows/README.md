# Flick for Windows

A native port of the Mac app: Rust on Win32, Direct2D and Windows composition, with real
Acrylic-style backdrop blur. One self-installing exe of a few MB, with no runtime to install.

## Install

1. Download [Flick for Windows](https://github.com/SrihariPHS/Flick/releases/download/windows-native-13/Flick-Windows-x64.exe).
2. Open it and choose **Install**. It goes in your own user folder, so it needs no administrator. If Windows says it
   protected your PC, choose **More info**, then **Run anyway**. The app isn't signed, and Windows warns about every
   app that isn't.
3. Flick opens and gets itself ready. Press **Sign in with ChatGPT**, then finish in your browser.
4. Pick an example and watch Flick do it.

You'll find Flick on your desktop, in the Start menu and in the notification area. It starts when you sign in to Windows,
and you can turn that off in Settings. When setup is done, Windows asks whether to pin Flick to your taskbar. Flick gets new releases by itself and puts them in place
the next time it starts, unless you turn off **Automatic updates** in Settings. You can also open a newer download. Your settings are kept, and so is your
installed copy if anything goes wrong.

From PowerShell:

```powershell
irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-13/Windows/Install.ps1 | iex
```

The script checks the download against the release's SHA-256 before running it, and the installed copy after. To check
by hand, compare `Get-FileHash .\Flick-Windows-x64.exe` with the `.sha256` file on the release. That shows the file is the
one on GitHub. It doesn't prove who built it.

### What setup fetches

For Codex, Flick downloads two programs from OpenAI into `%LOCALAPPDATA%\Flick\codex` if they’re missing.
On x64 the download is about 98 MB and takes about 377 MB on disk. Flick checks each program against a fixed SHA-256
and uses only that version. Uninstalling removes both. If you have the Claude CLI and are signed in to it, setup offers **Use Claude instead**.

## Use

Flick starts as a 212 × 32 pill. It widens as you type, up to 344, then grows upward.
A call takes 112 × 32. The bars follow the microphone and settle into dots in silence.
Turn on **Voice → Show what I say** for live captions. Answers appear briefly above the controls.

- **Click Flick on the taskbar** and the pill rises out of its button. Click again to return to typing. A dot on the button shows when
  Flick is listening, working or asking. Right-click it for a new chat, a call or Settings.
- **Ctrl+Alt+→** opens the pill ready to type (Ctrl+Alt+F if another app owns that shortcut).
  Press Enter to send. The keyboard then goes back to the app you were in.
- Tap **Ctrl+Alt+.** to start or end a call. Hold it while you speak for one request.
  Flick can open a named app or put it on the left or right while you speak. It waits for your full request before typing or clicking.
  With a voice profile or app approval required, it waits for the full request before opening an app too.
- During a call or task, click the **keyboard** or the status text to type to Flick. Press Enter to send. You can type while muted.
- The pill shows the current step, such as **Typing in Notepad**, and **Thinking** between steps. Stop stays on the right. Point at the pill or press Tab for Pause and other controls.
- The pill stays until you dismiss it. **Esc** or **×** closes the typing row over a task or a
  call, and hides the pill at rest. Your draft is kept.
- Drop files, folders or pictures on the pill, or paste them into it.
- Point at the pill. **＋** inside it adds the clipboard, a text file or the app in front, or runs the request in the background.
- Right-click the pill for a new chat, call options, its position, **Settings** (Ctrl+,) and Hide.
- Drag the pill by its background or status. Double-click its left edge to put it back.
- Flick also lives in the notification area, where you can quit it.

Calls use Windows' online speech when you have it turned on, which sends call audio to Microsoft. It is off on a new PC, and
then Flick listens with the speech that is on the PC instead. It never switches from local to online by itself. Requests
still go to your assistant. Switch later in **Settings → Voice → Local dictation** between calls.

**Settings → Voice → Sharper dictation** reads each phrase again on this PC with Cohere Transcribe 2 Nano once you
stop speaking. You still see words as you talk. It is on by default: the first call downloads 500 MB once, and uses
Windows' own words until that is done. It needs an x64 processor with AVX2; switch it off to skip the download.

In a call Flick sends your words ahead when you pause, so the AI is already at work when you turn out to be done. Nothing is
done or shown until you are, and more words take back what was sent. With a voice profile this is off, because whose voice it was
only shows at the end of the phrase.

Say “no, I said Priya” and Flick gets that name right from then on. **Settings → Memory → Learn corrections** switches that off and
forgets what it learned.

## Choose the AI

**Settings → Agent → Provider and model** lists what is on this PC: Codex, Claude, OpenCode, Ollama and LM Studio, with their
models. **Model server…** takes the address of one of your own. It has to use HTTPS, or be on your private network and need no key.
A key is kept in Windows Credential Manager.

Any of them works from the pill and stays started between requests. Each job on the PC goes through the same approvals. With a model
on this PC and local dictation on, nothing you say or type leaves it, except for what you ask Flick to look up or open.

When one runs out, the request is kept and **Choose another AI** goes on with it.

## Voice filter

Optional on x64. Run this in PowerShell, then open **Settings → Voice → Learn voice**
and speak for seven seconds. Use **Forget** there to delete your profile.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/SrihariPHS/Flick/windows-native-13/Windows/VoicePack.ps1)))
```

This downloads a pinned sherpa-onnx runtime and CAMPPlus model. The speaker profile
stays in `%LOCALAPPDATA%\Flick\Voice`. Matching can make mistakes. It cannot verify
identity. Choosing online speech still sends call audio to Microsoft for transcription.

## Several at once

- Press **Ctrl+T**, choose **＋** beside the pill or say “new Flick”. Up to five sit in a row, each with its own chat, task and call.
- Click a waiting one to open it, press **Ctrl+1** to **Ctrl+5**, or say “switch to the first Flick”. **Ctrl+W** closes the open one.
- Their work carries on. A call mutes when you leave it and comes back as you left it.
- They share one screen, so one waits while another is using it. Background tasks don't have to wait.

## Notes on the screen

- Ask “show me how this works”, “explain this chart” or “provide overlays” and Flick numbers the things it's talking about.
- Point at a number to read its note. Click it to keep the note open, then step through with the arrows or by saying
  “next note” or “show note 3”. Ask “explain 3 more” and that note gets the detail.
- The notes follow what they explain when it scrolls or moves, and hide while it's covered. Say “clear the numbers”
  or press **Clear** when you're done.

## While you work

- If you start using the PC while Flick works in front, it carries on behind your windows and gives the front back to you.
- Ask “remind me at five to call mum” or “every weekday at 9 open my reports”. Ask “what have you got planned?” for the list.
- Ask “show me how to do it” and Flick points at one step at a time, and waits until you have done it.
- **Settings → General → Stop with two presses of Esc** stops Flick from any app. It is off until you turn it on.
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
- If your allowance runs out, the request is kept. Press Play or say “resume” later, or go on with another AI.
- Try “What is this button?” while pointing at a control, or “Show my cursor”.
- Use **Settings → General → Set up Flick** to reopen the welcome screen.

## What Flick can do on your PC

Flick reads windows through UI Automation, types and clicks with ordinary input, and can
take a screenshot when asked. It asks before it opens or uses an app, and before a step
that sends, posts, submits, deletes or buys something. It never reads password fields.
Results say what Flick actually saw change. When it can't confirm something you still get
its answer, followed by the part it couldn't confirm.

Choose **Allow** to run the step once or **Don’t** to stop it. A spoken “allow” also
applies once. Permission to use an app lasts for that task.

- To remember permission to use an app or to send, post or submit in it, point at the
  question or press Tab and choose **Always allow**. Only this choice saves a rule.
- Deleting or buying always needs a separate decision.
- A “Yes”, “OK” or “Replace” that answers a question about deleting or replacing something
  asks every time.
- Betting, uninstalling, formatting, resetting, shutting down, closing without saving, cancelling
  a plan and turning off protection ask every time. So does a send you didn't ask for, such
  as one in a task that said "draft, don't send".
- Private mode neither uses nor saves approvals. **Settings → Agent → Forget approvals**
  clears them all.

During a call you can say "stop" while Flick works. The task stops and the call stays open.
You can also say "mute", "unmute", "pause", "resume", "repeat that", "allow"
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

Real builds and the checks of the real app happen on GitHub Actions (`.github/workflows/windows.yml`). The exe is
built once, then installed and used on several PCs at the same time with real keyboard and mouse input against a
fake agent. `ci/feel.ps1` films the pill and measures its motion, `ci/install.ps1` is a new PC, `ci/use.ps1` is
everyday use, `ci/many.ps1` is several Flicks and notes, `ci/calls.ps1` is calls and the light theme, `ci/give.ps1` is files
and pictures handed over, `ci/ais.ps1` is a model server of your own, and `ci/hear.ps1` counts the words heard wrong.

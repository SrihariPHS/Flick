# Flick for Windows

A native port of the Mac app: Rust on Win32, Direct2D and Windows composition, with real
Acrylic-style backdrop blur. One self-installing exe of a few MB, with no runtime to install.

## Install

1. Download `Flick-Windows-x64.exe` (most PCs) or `Flick-Windows-arm64.exe` (Snapdragon and
   other Arm PCs) from the release.
2. Run it. Flick installs for you only, in `%LOCALAPPDATA%\Programs\Flick`, with no
   administrator rights. It adds a Start menu entry, an entry in Settings → Apps →
   Installed apps, and a start at sign-in (you can turn that off in Flick's menu).
3. Run a newer exe to update. It checks the new copy starts before replacing the old one,
   and keeps your installed Flick if anything fails.

The exe is unsigned, so SmartScreen shows "Windows protected your PC". Choose **More info →
Run anyway** only if the SHA-256 of your download matches the `.sha256` file on the release:

```powershell
Get-FileHash .\Flick-Windows-x64.exe -Algorithm SHA256
```

A matching checksum proves the file is the one on GitHub. It doesn't prove who built it.

## Use

- **Ctrl+Alt+→** opens the composer (Ctrl+Alt+F if another app owns that shortcut).
- **Ctrl+Alt+.** starts or ends a call.
- Flick lives in the notification area. Its menu has the settings, Nook access and Quit.

For tasks, install the [Codex CLI](https://github.com/openai/codex) and sign in. Flick finds
`codex.exe` on your PATH, in npm's global folder or in WinGet's links.

Calls use Windows' online speech recognition. Turn on **Settings → Privacy & security →
Speech → Online speech recognition** and allow microphone access for desktop apps. Flick
opens the right page if either is off.

## What Flick can do on your PC

Flick reads windows through UI Automation, types and clicks with ordinary input, and can
take a screenshot when asked. It asks before it opens or uses an app, and before a step
that sends, posts, submits, deletes or buys something. It never reads password fields.
Results say what Flick actually saw change. A step it couldn't confirm is reported as
unconfirmed.

Flick remembers what you allow, so long tasks keep going:

- **Opening or using an app**, and **sending, posting or submitting** in an app: after you
  choose Always allow (or say "allow", or "send it" for a send), Flick does that in that
  app without asking again.
- **Deleting or buying**: an Allow covers the rest of that task only. The next task asks
  again.
- Betting, uninstalling, formatting and turning off protection ask every time. So does a
  send you didn't ask for, such as one in a task that said "draft, don't send".
- Private mode neither uses nor saves approvals. **Forget app approvals** in Flick's menu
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

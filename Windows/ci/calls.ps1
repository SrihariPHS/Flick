# The other half of drive.ps1, on a PC of its own so both run at once: resting, calls, the light theme, Nook and uninstalling.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }

Check ((Run-Exe $Exe @('--quiet') @{ FLICK_NO_LAUNCH = '1' }) -eq 0) 'installer exits cleanly'
$desktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Flick.lnk'
# Windows would open Flick by itself in the middle of these checks. It goes back before uninstalling.
$atSignIn = RunValue
Remove-ItemProperty $runKey -Name Flick
Set-Setting 'welcomed' $true
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ idle
Start-Sleep -Seconds 6
$f = Get-Process -Id $flick.Id
$cpu0 = $f.TotalProcessorTime.TotalMilliseconds
Start-Sleep -Seconds 20
$f.Refresh()
$cpu = $f.TotalProcessorTime.TotalMilliseconds - $cpu0
$mem = [math]::Round($f.WorkingSet64 / 1MB, 1)
$results.Add("INFO idle CPU over 20 s: $([math]::Round($cpu)) ms; working set $mem MB")
Check ($cpu -lt 400) 'close to no CPU at rest'

# ------------------------------------------------------------------ call, dark
# The microphone is replaced by a scripted transcript (FLICK_TEST_TRANSCRIPT). The phrase in
# FLICK_TEST_LATE arrives after hang-up, as a slow transcript from the service would.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'what can you do'; FLICK_TEST_LATE = 'open notepad' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Start-Sleep -Milliseconds 900
Shot '10-call-hearing-dark'
Check (LogHas 'speech: request' 20) 'a spoken phrase becomes a request'
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered'
Start-Sleep -Milliseconds 600
Shot '11-call-reply-dark'
Mark
Check (Press 'pill' 'EndCall') 'End call can be pressed'
Check (LogHas 'call ended' 5) 'the call ends'
Check (LogHas 'speech ignored: stale session' 10) 'a transcript arriving after hang-up is dropped'
Start-Sleep -Seconds 2
Check ((LogLacks 'speech: request') -and (LogLacks 'approval asked')) 'the late transcript starts nothing'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'the late "open notepad" opened nothing'
Shot '12-call-ended-dark'

# Half a sentence waits for the rest. Words said to someone else end without a reply.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'look up the|quiet walk near here|I was talking to someone else|yeah ben'; FLICK_TEST_GAP = '3000' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'speech: unfinished' 20) 'half a sentence waits'
Check (LogHas 'task finished: answer' 20) 'the rest of the sentence completes the request'
Check (LogHas 'speech ignored' 20) 'an aside is not a request'
Check (LogHas 'task finished: ignored' 20) 'words for someone else end quietly'
Start-Sleep -Milliseconds 500
Shot '12b-ignored-dark'
Press 'pill' 'EndCall' | Out-Null

# A spoken "allow" that arrives after hang-up must not approve the waiting step.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'auto_access' $false   # what was asked to be sent waits for a yes only then
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'send it'; FLICK_TEST_LATE = 'allow' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'approval asked: confirm=true' 25) 'a spoken send waits for approval'
# Press End call from a frame that already shows the approval row.
Check ($null -ne (Hit 'pill' 'Allow' 5)) 'the approval row shows during the call'
Start-Sleep -Milliseconds 700
Mark
Check (Press 'pill' 'EndCall' (Get-Date).AddSeconds(-0.5)) 'End call can be pressed while a step waits'
Check (LogHas 'call ended' 5) 'the call ends while the step still waits'
Check (LogHas 'speech ignored: stale session' 10) 'a late "allow" is dropped'
Start-Sleep -Seconds 2
Check (LogLacks 'approval answered') 'a late "allow" approves nothing'
Mark
Press 'pill' 'Deny' | Out-Null
Check (LogHas 'task finished: blocked' 20) 'the waiting step still needs a person and Deny ends it'

# Muted, with "Unmute by voice" on: only "unmute" gets through.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'mute|open notepad|allow|unmute|what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'call muted' 20) 'saying "mute" mutes'
Start-Sleep -Milliseconds 300
Shot '20-call-muted-dark'
Check (LogHas 'call unmuted' 30) 'saying "unmute" unmutes'
Check ((LogCount 'speech ignored: muted') -ge 2) 'phrases while muted are ignored'
Check (LogHas 'task finished: answer' 25) 'after unmuting, a question is answered'
Check (((LogCount 'speech: request') -eq 1) -and (LogLacks 'approval asked')) 'nothing said while muted ran'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'the muted "open notepad" opened nothing'
Press 'pill' 'EndCall' | Out-Null

# Muted, with "Unmute by voice" off: the microphone is let go until Unmute is pressed.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'voice_unmute' $false
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'mute|open notepad|unmute'; FLICK_TEST_TRANSCRIPT_RESUME = 'what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'recognition suspended' 20) 'muting without voice unmute stops listening'
Mark
Start-Sleep -Seconds 8
Check ((LogLacks 'speech ignored') -and (LogLacks 'speech: ')) 'nothing is heard while listening is off'
Mark
Check (Press 'pill' 'Mute') 'Unmute can be pressed'
Check (LogHas 'recognition resumed' 5) 'unmuting starts listening again'
Check (LogHas 'task finished: answer' 25) 'speech after unmuting works'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'nothing from the muted time ran'
Press 'pill' 'EndCall' | Out-Null
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'voice_unmute' $true

# The recognition session ends by itself mid-call and comes back.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = '!drop|what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'recognition interrupted; restarting' 20) 'a dropped recognition session is noticed'
Check (LogHas 'task finished: answer' 25) 'the call keeps working after the session comes back'
Check (-not (LogLacks 'speech: request')) 'the phrase after the drop is heard'
Press 'pill' 'EndCall' | Out-Null

# ------------------------------------------------------------------ light theme
Set-Setting 'welcomed' $false
Set-Setting 'auto_access' $false   # what was asked to be sent waits for a yes only then
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
Shot '12b-welcome-light'
Check (Press 'settings' 'SetupDone') 'finish light setup'
Check (Focus-Composer) 'focus after light setup'
[In]::Type('What is on my screen?')
Shot '13-typing-light'
# An earlier step docked the pill, so home is wherever the first double-click puts it.
$docked = Hit 'pill' 'Grip' 2
if ($docked) { [In]::Click($docked.x,$docked.y); [In]::Click($docked.x,$docked.y); Start-Sleep -Milliseconds 700 }
$grip = Hit 'pill' 'Grip' 2
if ($grip) { [In]::Drag($grip.x,$grip.y,-120,300) }
$low = Hit 'pill' 'Grip' 2
Check ($grip -and $low -and [Math]::Abs($low.y-$grip.y-300) -lt 8) 'the grip moves the pill at rest'
Shot '13a-pill-moved'
if ($low) { [In]::Click($low.x,$low.y); [In]::Click($low.x,$low.y); Start-Sleep -Milliseconds 700 }
$home2 = Hit 'pill' 'Grip' 2
Check ($grip -and $home2 -and [Math]::Abs($home2.x-$grip.x) -lt 6 -and [Math]::Abs($home2.y-$grip.y) -lt 12) 'a double-click puts it back'
Check (Settings-Box) 'open light settings'
Shot '13b-settings-light'
Check (Press 'settings' 'Page(2)') 'open light voice preferences'
Shot '13c-voice-light'
Check (Press 'settings' 'Page(3)') 'open light agent preferences'
Shot '13d-agent-light'
Check (Press 'settings' 'Page(4)') 'open light memory'
Shot '13e-memory-light'
Check (Press 'settings' 'Back') 'close light settings'
Check ((Pill).draft -eq 'What is on my screen?') 'the draft is intact'
Composer
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'typed question answered in light theme'
Start-Sleep -Milliseconds 600
Shot '14-answered-light'
Composer
Start-Sleep -Milliseconds 400
Shot '15-follow-up-light'
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true' 20) 'Send asks in light theme too'
Start-Sleep -Milliseconds 600
Shot '16-send-approval-light'
Press 'pill' 'Deny' | Out-Null
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light'; FLICK_TEST_TRANSCRIPT = 'what can you do' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Start-Sleep -Milliseconds 900
Shot '17-call-hearing-light'
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered in light theme'
Start-Sleep -Milliseconds 600
Shot '18-call-reply-light'
Press 'pill' 'EndCall' | Out-Null

# Inspect the actual host backdrop separately from the Windows Server fallback.
foreach ($appearance in 'light','dark') {
    $flick = Start-Flick ($base + @{ FLICK_THEME = $appearance; FLICK_GLASS = '1' })
    [In]::Chord([uint16[]]@(0x1B))
    Composer
    Shot "21-input-$appearance"
    Check (Settings-Box) "open $appearance settings over host backdrop"
    [In]::Move(10,10)
    Shot "22-settings-$appearance"
}
# ------------------------------------------------------------------ reduced motion
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_REDUCED_MOTION = '1' })
[In]::Chord([uint16[]]@(0x1B))
Composer
Shot '19-reduced-motion-dark'
[In]::Chord([uint16[]]@(0x1B))

# ------------------------------------------------------------------ Nook link (test pipe)
$pipe = '\\.\pipe\Flick.Nook.ci'
$flick = Start-Flick ($base + @{ FLICK_NOOK_PIPE = $pipe }) @('--nook-test')
$probeOut = Join-Path $Out 'nook-probe.txt'
$env:FLICK_NOOK_PIPE = $pipe
$probe = Start-Process -FilePath $installed -ArgumentList '--nook-probe', '--portable' -PassThru -RedirectStandardOutput $probeOut
if (-not $probe.WaitForExit(30000)) { $probe.Kill() }
Remove-Item Env:FLICK_NOOK_PIPE
$said = Get-Content $probeOut -Raw
Check ($probe.ExitCode -eq 0) 'Nook client gets the hello and a full state'
Check ($said -match '"accessKey"' -and $said -match '"canSubmit"') 'Nook state carries every field'
Check ($said -match '"title":"Flick 2' -and $said -match '"lacks"') 'Nook hears the pill''s own words, and a second Flick opens beside the first'

# ------------------------------------------------------------------ opened with Nook on the PC
# A Nook that shows Flick but never comes. Nook's own checks use the real one.
$nookData = Join-Path $env:TEMP 'flick-nook'; New-Item $nookData -ItemType Directory -Force | Out-Null
$nookExe = Join-Path $nookData 'Nook.exe'; Copy-Item "$env:SystemRoot\System32\where.exe" $nookExe
$withNook = $base + @{ NOOK_DATA = $nookData; FLICK_NOOK = $nookExe; FLICK_NOOK_PIPE = $pipe }
[System.IO.File]::WriteAllText("$nookData\settings.json", '{"flick.show": true}')
$flick = Start-Flick $withNook
Check (LogHas 'opening in Nook' 2) 'opening Flick asks Nook to show it'
Check ($null -eq (Hit 'pill' 'Field' 1)) 'and its own pill waits meanwhile'
Check (LogHas "Nook didn't come" 12) 'when Nook does not come'
Check ($null -ne (Hit 'pill' 'Field' 5)) 'Flick shows itself'
Shot '23-nook-did-not-come'
$flick = Start-Flick $withNook @('--login')
Check ((LogLacks 'opening in Nook') -and $null -eq (Hit 'pill' 'Field' 1)) 'at sign-in it neither opens Nook nor shows a second pill'
[System.IO.File]::WriteAllText("$nookData\settings.json", '{"flick.show": false}')
$flick = Start-Flick $withNook
Check ((LogLacks 'opening in Nook') -and $null -ne (Hit 'pill' 'Field' 5)) 'with Nook not showing Flick, it opens as always'
Remove-Item $nookData -Recurse -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ uninstall
# Flick is left running: the uninstaller has to close it itself.
if (Test-Path $log) { Copy-Item $log (Join-Path $Out 'flick.log') }
Set-ItemProperty $runKey -Name Flick -Value $atSignIn
$running = Get-Process Flick -ErrorAction SilentlyContinue
Check ($null -ne $running) 'Flick is running before uninstall'
$code = Run-Exe $installed @('--uninstall', '--quiet')
Check ($code -eq 0) 'uninstaller exits cleanly'
$gone = Wait-Gone $installDir 20
Check $gone 'uninstall removes the program folder'
if (-not $gone) { Get-ChildItem $installDir -Force | ForEach-Object { $script:results.Add("INFO still there: $($_.Name) $($_.Length)") } }
Check (-not (Test-Path $menuLink)) 'uninstall removes the Start menu entry'
Check (-not (Test-Path $uninstallKey)) 'uninstall removes the Installed apps entry'
Check (-not (Test-Path $desktopLink)) 'uninstall removes the desktop icon'
Check (-not (Test-Path (Join-Path $local 'codex'))) 'uninstall removes the helper it fetched'
Check ($null -eq (RunValue)) 'uninstall removes the start at sign-in'
Start-Sleep -Seconds 1
Check ($null -eq (Get-Process Flick -ErrorAction SilentlyContinue)) 'no Flick is left running'
Check (Test-Path $settingsFile) 'a quiet uninstall keeps settings'
Check (Wait-Gone (Join-Path ([IO.Path]::GetTempPath()) 'Flick-removed-*.exe') 20) 'uninstall leaves no copy in the temp folder'

$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

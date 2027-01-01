# Calls, the light theme, glass, reduced motion and the Nook link.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
Install-Flick
if ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch') { . "$PSScriptRoot/early.ps1" }

# ------------------------------------------------------------------ call, dark
# The microphone is replaced by a scripted transcript (FLICK_TEST_TRANSCRIPT). The phrase in
# FLICK_TEST_LATE arrives after hang-up, as a slow transcript from the service would.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'what can you do'; FLICK_TEST_LATE = 'open notepad' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (Soon { (Pill).title -eq 'Listening' }) 'the mic is ready before Flick says Listening'
Check ((Pill).width -eq 112 -and (Pill).height -eq 32 -and -not (Pill).captions) 'a call starts as a quiet capsule'
Shot '10a-listening' 250
Check (Soon { (Pill).title -eq 'Hearing you…' -and (Pill).detail -match 'what' }) 'the first words reach Flick while speaking'
Check ((Pill).width -eq 112 -and (Pill).height -eq 32) 'speech stays in the meter by default'
Shot '10-call-hearing-dark' 250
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

# Hold the same shortcut instead of tapping it. The final words can arrive after release.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'what can you do'; FLICK_TEST_SETTLE = '800' })
[In]::Chord([uint16[]]@(0x1B))
Mark
[In]::TalkKey($true)
try { Check (Soon { (Pill).detail -match 'what can' } 8) 'hold the shortcut through speech' }
finally { [In]::TalkKey($false) }
Check (LogHas 'call ended' 5) 'releasing after a hold ends the call'
Check (LogHas 'task finished: answer' 15) 'the words in progress were delivered'
Check ((LogCount 'speech: request') -eq 1) 'one request from the hold'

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
Check ((Pill).title -eq 'Muted' -and (Pill).detail -match 'unmute') 'muted says how to unmute by voice'
Shot '20-call-muted-dark'
Check (LogHas 'call unmuted' 30) 'saying "unmute" unmutes'
Check ((LogCount 'speech ignored: muted') -ge 2) 'phrases while muted are ignored'
Check (LogHas 'task finished: answer' 25) 'after unmuting, a question is answered'
Check (((LogCount 'speech: request') -eq 1) -and (LogLacks 'approval asked')) 'nothing said while muted ran'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'the muted "open notepad" opened nothing'
Press 'pill' 'EndCall' | Out-Null

# Said while muted, and unmuted by hand before the words are made out: they were not for Flick.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'mute|open notepad|what can you do'; FLICK_TEST_GAP = '1500'; FLICK_TEST_SETTLE = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'call muted' 20) 'saying "mute" mutes before a phrase'
Start-Sleep -Milliseconds 4100
Check (Press 'pill' 'Mute') 'Unmute can be pressed while a phrase is being made out'
Check (LogHas 'speech ignored: said while muted' 8) 'the words said while muted are left out'
Check ((LogLacks 'speech: request') -and $null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'and nothing is done on them'
Check (LogHas 'task finished: answer' 25) 'the next words are heard as usual'
Press 'pill' 'EndCall' | Out-Null

# A step that comes while the person is speaking waits for what they say.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'late step fixture|stop'; FLICK_TEST_GAP = '100'; FLICK_TEST_SETTLE = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (Soon { (Pill).title -eq 'Thinking' -and (Pill).detail -eq 'stop' } 15) 'interrupting words appear while the task is running'
Shot '10b-interrupt' 0
Check (LogHas 'speech: stop' 25) '"stop" is heard while a step waits'
Check (LogHas 'task finished: stopped' 5) 'the task ends'
Check (Soon { (Pill).title -eq 'Listening' -and (Pill).words -match 'Stopped' }) 'the call stays open after Stop'
Shot '10c-stopped'
Start-Sleep -Seconds 2
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'and the step that waited was not done'
Press 'pill' 'EndCall' | Out-Null

# Going to another Flick in the middle of a phrase. What the first had begun on is over.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'read Notepad'; FLICK_TEST_SETTLE = '6000' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Start-Sleep -Milliseconds 3200
Composer; [In]::Type('new flick'); [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'early: dropped' 8) 'going to another Flick takes the early start back'
Composer; [In]::Chord([uint16[]]@(0x11, 0x31)); Start-Sleep -Milliseconds 700
Mark
Composer; [In]::Type('what can you do'); [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'back in the first, a new request is what gets done'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'not the one from before'
Press 'pill' 'EndCall' | Out-Null

# Muted, with "Unmute by voice" off: the microphone is let go until Unmute is pressed.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'voice_unmute' $false
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'mute|open notepad|unmute'; FLICK_TEST_TRANSCRIPT_RESUME = 'what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'recognition suspended' 20) 'muting without voice unmute stops listening'
Check (Soon { (Pill).detail -eq 'Mic off' }) 'the pill distinguishes a released mic from voice unmute'
Shot '20b-mic-off'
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
Check (Soon { (Pill).title -eq 'Reconnecting…' }) 'lost speech is not shown as Listening'
Shot '20c-reconnecting' 350
Check (LogHas 'task finished: answer' 25) 'the call keeps working after the session comes back'
Check (-not (LogLacks 'speech: request')) 'the phrase after the drop is heard'
Press 'pill' 'EndCall' | Out-Null

# A terminal mic failure ends only the call, returns the typing row, and discards late words.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light'; FLICK_TEST_TRANSCRIPT = '!mic'; FLICK_TEST_LATE = 'open notepad' })
Mark
CallKey
Check (LogHas 'recognition failed' 12) 'the unavailable mic is reported'
Check (Soon { (Pill).title -eq 'Call ended' -and (Pill).typing }) 'typing returns without a phantom call'
Check ($null -ne (Hit 'pill' 'Talk' 3) -and $null -eq (Hit 'pill' 'EndCall' 1)) 'the mic can be tried again'
Shot '20d-no-mic'
Check (LogHas 'speech ignored: stale session' 5) 'late words after mic failure start nothing'
Check (Press 'pill' 'Talk') 'try the mic again'
Check (Soon { (Pill).title -eq 'Listening' }) 'a fresh session starts'
Check (Press 'pill' 'EndCall') 'hang up before another failure'

# The test agent echoes the request it receives. Check both ends of the
# correction, including a restart, without logging or capturing microphone audio.
function Learned-Words {
    (Get-Content $settingsFile -Raw | ConvertFrom-Json).learned_words
}
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'find mail from Preeya|no, I said Priya'; FLICK_TEST_GAP = '1800' })
[In]::Chord([uint16[]]@(0x1B))
CallKey
$until = (Get-Date).AddSeconds(25)
while ((Get-Date) -lt $until -and !(Learned-Words)) { Start-Sleep -Milliseconds 250 }
$pair = @(Learned-Words)
Check ($pair.Count -eq 1 -and $pair[0].heard -eq 'preeya' -and $pair[0].meant -eq 'Priya') 'save only the corrected name on this PC'
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'show mail from Preeya' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'task finished: answer' 20) 'a fresh call finishes after restarting'
Start-Sleep -Milliseconds 500
Check ((Pill).words -match 'show mail from Priya') 'the test agent received the corrected name after restart'
Shot '12c-corrected'
Check (Press 'pill' 'EndCall') 'end the correction check'

# The model starts on the words at a pause, and the phrase turns out to be over a moment later, as it does with a real voice.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'what can you do'; FLICK_TEST_SETTLE = '900' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'early: used' 20) 'the model is at work before the phrase is over'
$ahead = if ((Fresh) -match 'early: used, (\d+) ms') { [int]$Matches[1] } else { 0 }
$results.Add("INFO the model had $ahead ms more than it would have had")
Check ($ahead -ge 400) 'and that saves most of the wait'
Check (LogHas 'task finished: answer' 20) 'it is answered once the phrase is over'
Check ((LogCount 'task finished') -eq 1) 'and only once'
Press 'pill' 'EndCall' | Out-Null
# An explicit app can open at a pause. The model waits to type until the end.
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
$flick = Start-Flick ($base + @{ FLICK_TEST_REQUIRE_EARLY = '1'; FLICK_TEST_TRANSCRIPT = ('open Notepad ' + [char]0x2026 + ' and type hello from Flick'); FLICK_TEST_SETTLE = '900' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'early: dropped' 20) 'going on after a pause takes the first words back'
Check (Soon { (Get-Process notepad -ErrorAction SilentlyContinue).MainWindowHandle -gt 0 } 2) 'the named app opens during the sentence'
Check ((LogLacks 'speech: request') -and (LogCount 'opened while they spoke') -eq 1) 'one opening before the final words'
Shot '12e-early' 0
Check (LogHas 'early: used' 20) 'the whole sentence is what counts'
Check (LogHas 'task finished: verified' 40) 'and it is done and checked'
Check ((LogCount 'task finished') -eq 1) 'once'
Check ((LogCount 'opened while they spoke') -eq 1) 'a repeated hypothesis does not open the app again'
Press 'pill' 'EndCall' | Out-Null
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
Check (Settings-Box 4) 'open correction memory'
Shot '12d-words'
Check (Press 'settings' 'Option(422)') 'forget learned words'
Check (Soon { @(Learned-Words).Count -eq 0 }) 'forget removes saved pairs from disk'
Check (Press 'settings' 'Option(421)') 'turn correction learning off'
Check (!(Get-Content $settingsFile -Raw | ConvertFrom-Json).learn_words) 'the learning switch persists'
Check (Press 'settings' 'Option(421)') 'restore correction learning'
Check (Press 'settings' 'Back') 'close correction memory'

# ------------------------------------------------------------------ light theme
Set-Setting 'welcomed' $false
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
if ($grip) { [In]::Drag($grip.x,$grip.y,-120,-300) }
# The last frame can still be the one from before the pill was let go.
for ($i = 0; $i -lt 15; $i++) { $low = Hit 'pill' 'Grip' 2; if ($grip -and $low -and [Math]::Abs($low.y-$grip.y+300) -lt 8) { break }; Start-Sleep -Milliseconds 100 }
Check ($grip -and $low -and [Math]::Abs($low.y-$grip.y+300) -lt 8) 'the grip moves the pill at rest'
Shot '13a-pill-moved'
if ($low) { [In]::Click($low.x,$low.y); [In]::Click($low.x,$low.y); Start-Sleep -Milliseconds 700 }
$home2 = Hit 'pill' 'Grip' 2
Check ($grip -and $home2 -and [Math]::Abs($home2.x-$grip.x) -lt 6 -and [Math]::Abs($home2.y-$grip.y) -lt 12) 'a double-click puts it back'
Check (Settings-Box) 'open light settings'
Shot '13b-settings-light'
Check (Press 'settings' 'Page(2)') 'open light voice preferences'
Check (Press 'settings' 'Option(7)') 'turn on live words'
Check (Soon { (Pill).captions }) 'the Voice switch is on'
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
Check (Soon { (Pill).title -eq 'Hearing you…' -and (Pill).height -gt 50 }) 'captions appear only after enabling them'
Shot '17-call-hearing-light' 220
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered in light theme'
Start-Sleep -Milliseconds 600
Shot '18-call-reply-light'
Press 'pill' 'EndCall' | Out-Null

# Inspect the actual host backdrop separately from the Windows Server fallback.
foreach ($appearance in 'light','dark') {
    $flick = Start-Flick ($base + @{ FLICK_THEME = $appearance; FLICK_GLASS = '1' })
    [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 500
    Composer
    Shot "21-input-$appearance"
    Check (Settings-Box) "open $appearance settings over host backdrop"
    [In]::Move(10,10)
    Shot "22-settings-$appearance"
}
# ------------------------------------------------------------------ reduced motion
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_REDUCED_MOTION = '1' })
[In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 500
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
Finish

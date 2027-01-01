# Several Flicks, numbered notes, files, the pill as a drop, and Flick at rest.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
Install-Flick
$heard = Join-Path $env:TEMP 'flick-controls.json'
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ several Flicks in a row
Composer
[In]::Type('count slowly')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 900
$h = Hit 'pill' 'Composer' 2
if ($h) { [In]::Move($h.x, $h.y) }
Check ($null -ne (Hit 'row' 'NewFlick' 4)) 'the + shows beside a working pill'
Shot '30-plus-dark'
Check (Press 'row' 'NewFlick') 'a new Flick can be added while one works'
Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.flicks -eq 2 -and $s.place -eq 2 -and $s.typing -and [In]::Front() -eq 'Flick pill') 'the new one is open and ready to type in'
Check ($null -ne (Hit 'row' 'StopFlick(0)' 3)) 'the first one waits beside it, still working'
Shot '31-two-dark'
Mark
[In]::Type('what is two and two')
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'the second answers while the first works'
Shot '32-two-answered-dark'
Check (Press 'row' 'Turn(0)') 'a click on the waiting one opens it'
Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.place -eq 1 -and $s.title -match 'thinking') 'it is as it was left, still working'
Check ($null -ne (Hit 'row' 'CloseFlick(1)' 3)) 'the other waits on its other side'
Shot '33-turned-dark'
Mark
Check (Press 'pill' 'Stop') 'the first can be stopped'
Check (LogHas 'task finished: stopped' 15) 'and only that one stops'
Composer
[In]::Chord([uint16[]]@(0x11, 0x32)); Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.place -eq 2 -and $s.words -match 'two and two') 'Ctrl+2 goes to the second, with its reply'
Composer
[In]::Type('new flick')
[In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
Check ((Pill).flicks -eq 3 -and (Pill).draft -eq '') 'the words for it add a third, and are not sent'
Shot '34-three-dark'
[In]::Chord([uint16[]]@(0x11, 0x57)); Start-Sleep -Milliseconds 900
Check ((Pill).flicks -eq 2) 'Ctrl+W closes the open one'
Check ((Press 'row' 'CloseFlick(0)') -and (Pill).flicks -eq 1) 'the × on a waiting one closes it'
Start-Sleep -Milliseconds 500
Shot '35-one-again-dark'
Check (@(Get-Process Flick).Count -le 2) 'a closed Flick leaves nothing running'

# ------------------------------------------------------------------ numbered notes
$panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'controls.ps1'), '-Log', $heard -PassThru
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Controls')) { Start-Sleep -Milliseconds 250 }
Start-Sleep -Seconds 1
foreach ($look in 'dark', 'light') {
    # Dark: every note always says its words, and only a click opens one. Light: that is switched off, so there are only numbers and pointing opens one.
    if ($look -eq 'light') { Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500; Set-Setting 'note_words' $false; $flick = Start-Flick ($base + @{ FLICK_THEME = 'light' }) }
    Composer
    [In]::Type('notes fixture, explain the controls')
    Mark
    [In]::Chord([uint16[]]@(0x0D))
    if (Hit 'pill' 'Allow' 5) { Press 'pill' 'Allow' | Out-Null }
    Check (LogHas 'task finished' 20) "the things in a window are numbered ($look)"
    $one = Hit 'notes' 'Note(1)' 5
    Check ($one -and (Hit 'notes' 'Note(3)' 2)) "three numbers are on screen ($look)"
    [In]::Move(10, 700)
    Shot "36-notes-$look"
    if ($one) { [In]::Move($one.x, $one.y); Start-Sleep -Milliseconds 400 }
    if ($look -eq 'dark') { Check ((Pill).note -ne 1) "pointing at a note with words changes nothing ($look)" }
    else { Check ((Pill).note -eq 1) "pointing at a number opens it ($look)" }
    Shot "37-note-hover-$look"
    if ($one) { [In]::Click($one.x, $one.y); Start-Sleep -Milliseconds 300; [In]::Move(10, 700); Start-Sleep -Milliseconds 500 }
    Check ((Pill).note -eq 1) "a click keeps it open ($look)"
    Shot "38-note-open-$look"
    Composer
    [In]::Type('next note')
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 500
    Check ((Pill).note -eq 2) "the words go to the next one ($look)"
    $one = Hit 'notes' 'Note(1)' 2
    [In]::Shift('Flick Controls', 140, 60); Start-Sleep -Milliseconds 1200
    $moved = Hit 'notes' 'Note(1)' 2
    $results.Add("INFO the note went from $($one.x),$($one.y) to $($moved.x),$($moved.y)")
    Check ($one -and $moved -and [Math]::Abs($moved.x - $one.x - 140) -lt 6 -and [Math]::Abs($moved.y - $one.y - 60) -lt 6) "the notes stay on their things when the window moves ($look)"
    Shot "39-notes-moved-$look"
    [In]::Shift('Flick Controls', -140, -60)
    if ($look -eq 'dark') {
        $over = Start-Process notepad -WindowStyle Maximized -PassThru
        $tag = Hit 'notes' 'Tag' 30
        Check ([bool]$tag) 'with another window over them the notes wait as one tag'
        Shot '40-notes-behind-dark'
        if ($tag) { [In]::Click($tag.x, $tag.y) }
        Check ([bool](Hit 'notes' 'Note(1)' 5)) 'a click on the tag brings their window and the notes back'
        [In]::Move(10, 700)
        Shot '41-notes-back-dark'
        Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
    }
    Composer
    [In]::Type('clear the numbers')
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 500
    Check (@((Pill).notes).Count -eq 0) "and they can be cleared ($look)"
}

# ------------------------------------------------------------------ files, waiting, closing, and ending at once
Remove-Item (Join-Path $env:TEMP 'flick-filing.log') -Force -ErrorAction SilentlyContinue
$longNote = Join-Path $env:TEMP 'flick-long-note.txt'
Set-Content -Path $longNote -Value (("Another row of the timetable.`r`n" * 300) + 'Last departure at 20:45')
Start-Process notepad -ArgumentList "`"$longNote`""; Start-Sleep -Seconds 2
Composer
[In]::Type('filing fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
$end = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $end -and (LogLacks 'task finished')) { if (Hit 'pill' 'Allow' 1) { Press 'pill' 'Allow' | Out-Null } }
$filing = Get-Content (Join-Path $env:TEMP 'flick-filing.log') -Raw -ErrorAction SilentlyContinue
$results.Add("INFO filing:`n$filing")
$docs = [Environment]::GetFolderPath('MyDocuments'); $desk = [Environment]::GetFolderPath('Desktop')
Check ((Test-Path "$docs\Flick test\list.txt") -and (Get-Content "$docs\Flick test\list.txt") -eq 'milk') 'a folder and a text file are made in Documents'
Check ((Test-Path "$desk\Flick test.zip") -and (Test-Path "$desk\Flick test\LIST two.txt")) 'it is zipped, unzipped and renamed on the Desktop'
Check ($filing -match 'already has list.txt, so nothing was done') 'nothing that is there is replaced'
Check ($filing -match 'Only files in Desktop, Documents and Downloads') 'a file elsewhere is refused'
Check ($filing -match 'CheckBox "I agree"' -and $filing -match 'ok=false\r?\nNothing matched in that time') 'a checkbox already seen is not a new event and a timeout fails the watch'
Check ($filing -match 'No change for 2 s') 'it can wait for a window to come to rest'
Check ($filing -match 'Last departure at 20:45') 'one page read finds the last row of a long Notepad document without scrolling'
Check ($filing -match '(?i)notepad has closed|notepad is still open') 'an app is closed, or says why not'
Remove-Item $longNote -ErrorAction SilentlyContinue
Remove-Item "$docs\Flick test", "$desk\Flick test", "$desk\Flick test.zip" -Recurse -Force -ErrorAction SilentlyContinue
Composer
[In]::Type('quick fixture in the controls')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: verified' 10) 'a step that shows it worked ends the request'
Start-Sleep -Milliseconds 500
Check ((Pill).words -eq 'Done.') "without waiting for the model, it says '$((Pill).words)'"
Composer
[In]::Type('have another flick count')
[In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Seconds 3
Check ((Pill).flicks -eq 2) 'another Flick starts for a task of its own'
Shot '42-another-flick'

# ------------------------------------------------------------------ you go on working while Flick works
# First left alone, for the time it takes. Then a person writes in another app in the middle of it: slowly, quickly,
# with rests, with the mouse, and just as Flick takes the front for a moment. Every letter has to land in their app, and every setting in Flick's.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
$words = 'dear all, the meeting moved to three. bring the new plans, please. thanks!'
$alone = 0
foreach ($hand in 'none', 'slow', 'quick', 'rests', 'mouse', 'meets') {
    Kill-Notepad; Set-Content -Path $heard -Value '{}'
    $mine = $null
    if ($hand -ne 'none') {
        $note = Join-Path $env:TEMP "flick-person-$hand.txt"; Set-Content $note '' -NoNewline
        Start-Process notepad $note; Start-Sleep -Seconds 2
        for ($i = 0; $i -lt 40 -and [In]::Front() -notmatch 'flick-person'; $i++) { Start-Sleep -Milliseconds 150 }
        $mine = [In]::GetForegroundWindow()
    }
    Composer
    [In]::Type('takeover fixture')
    Mark
    [In]::Follow()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(0x0D))
    if (!$mine) {
        Check (Soon { (Pill).title -eq 'Editing a field' } 4) 'a running action replaces Thinking'
        Shot '43-current-step' 0
    }
    if ($mine) {
        Start-Sleep -Milliseconds 1100
        # The person clicks into their own window and starts.
        [In]::Pick($mine)
        switch ($hand) {
            'slow' { [In]::Hands($words, 110) }
            'meets' { Start-Sleep -Milliseconds 300; $met = [In]::Meets('Flick Controls', $words, 28) }
            'quick' { [In]::Hands($words, 28); [In]::Hands($words, 28) }
            'rests' { foreach ($part in $words -split '(?<=, )') { [In]::Hands($part, 45); Start-Sleep -Milliseconds 1100 } }
            'mouse' { foreach ($i in 1..60) { [In]::Move(700 + ($i % 9) * 12, 420); [In]::Nudge(); Start-Sleep -Milliseconds 60 }; [In]::Hands($words, 45) }
        }
    }
    $ended = LogHas 'task finished' 60
    $took = $clock.Elapsed.TotalSeconds
    $results.Add("INFO the front ($hand): $([In]::Followed())")
    Shot "43-takeover-$hand"
    $got = Get-Content $heard -Raw | ConvertFrom-Json
    $results.Add("INFO takeover, $hand`: $([math]::Round($took, 1)) s, the form heard $($got | ConvertTo-Json -Compress), Flick said '$((Pill).words)'")
    Check ($ended -and $got.size -eq 'Extra Large' -and $got.agree -eq $true -and $got.volume -eq 40 -and $got.opened -eq 'beta.txt') "Flick finishes its own work ($hand)"
    if ($hand -eq 'none') { $alone = $took; continue }
    [In]::Pick($mine); Start-Sleep -Milliseconds 400
    $text = (Notepad-Text).Trim()
    $want = if ($hand -eq 'quick') { $words + $words } else { $words }
    $results.Add("INFO the person's text ($hand): $text")
    Check ($text -ceq $want) "the person's own typing all lands in their app ($hand)"
    # A step in front may have to wait for the hands to rest, so the typing itself is allowed for.
    Check ($took -lt $alone + 14) "and it costs Flick little time ($hand, $([math]::Round($took - $alone, 1)) s more)"
}
Check $met 'one of them began just as Flick took the front'
Kill-Notepad

# ------------------------------------------------------------------ shown one step at a time, done by the person
Set-Content -Path $heard -Value '{}'
Composer; Mark; [In]::Type('guiding fixture'); [In]::Chord([uint16[]]@(0x0D))
# Waits for the note of the step, then does it by hand where the control is.
function Step-Shown([string]$words) {
    for ($i = 0; $i -lt 60; $i++) { $p = Pill; if (@($p.notes).Count -eq 1 -and $null -ne $p.note -and $p.notes[0].says -match $words) { return $true }; Start-Sleep -Milliseconds 150 }
    return $false
}
Check (Step-Shown 'tick this') 'the first step is shown'; Shot '44-step-1'
[In]::Click(600, 640); Start-Sleep -Milliseconds 900
Check (@((Pill).notes).Count -eq 1 -and (LogLacks 'task finished')) 'a click elsewhere is not the step'
[In]::Click(155, 190); Start-Sleep -Milliseconds 1500
Check ($null -ne (Get-Content $heard -Raw | ConvertFrom-Json).agree) 'the click reached the app itself'
Check (Step-Shown 'choose this') 'then comes the second'; Shot '44-step-2'
# This one by the keyboard, without the mouse coming near.
[In]::Chord([uint16[]]@(0x20)); Start-Sleep -Milliseconds 1500
Check (Step-Shown 'press this') 'and the third, once the box was switched by the keyboard'; Shot '44-step-3a'
[In]::Click(278, 368); Start-Sleep -Milliseconds 1500
Check (Step-Shown 'say next') 'and the last'; Shot '44-step-3'
Composer; [In]::Type('next'); [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished' 20) 'saying next goes on as well'
Start-Sleep -Milliseconds 500; $p = Pill
Check ($p.words -match 'They (clicked|switched) it.* \| They switched it.* \| They clicked it.* \| They have not clicked it, but said something') "each step was noticed as it was done ($($p.words))"
Check (@($p.notes).Count -eq 0) 'no note is left behind'
# Closing the note is an answer too: the task may not go on waiting for a step nobody can see.
Composer; Mark; [In]::Type('guiding fixture'); [In]::Chord([uint16[]]@(0x0D))
Check (Step-Shown 'tick this') 'the first step is shown again'
Composer; [In]::Type('clear the numbers'); [In]::Chord([uint16[]]@(0x0D))
Check (Step-Shown 'choose this') 'closing the note of a step is heard by the task'
# So it is after going to another Flick and back.
Composer; [In]::Type('new flick'); [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
Check ((Pill).place -eq 2 -and @((Pill).notes).Count -eq 0) 'another Flick shows no step of the first'
Composer; [In]::Chord([uint16[]]@(0x11, 0x31))
Check (Step-Shown 'choose this') 'the step is there again on the way back'
Composer; [In]::Type('clear the numbers'); [In]::Chord([uint16[]]@(0x0D))
Check (Step-Shown 'press this') 'and closing its note is still heard by the task'

# ------------------------------------------------------------------ Esc twice, for those who want it
# Off, then on, and with what looks like it but isn't.
function Count-Slowly() {
    Composer
    [In]::Type('slowly count')
    Mark
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 700
    [In]::Move(10, 700); [In]::Click(60, 700); Start-Sleep -Milliseconds 300
}
function Esc() { [In]::Chord([uint16[]]@(0x1B)) }
foreach ($on in $false, $true) {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
    Set-Setting 'esc_stops' $on
    $flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
    Count-Slowly
    if ($on) {
        Esc; Start-Sleep -Milliseconds 1300; Esc; Start-Sleep -Milliseconds 500
        Check (LogLacks 'task finished: stopped') 'Esc twice, slowly, stops nothing'
        Start-Sleep -Milliseconds 900
        [In]::Hold(0x1B, 12); Start-Sleep -Milliseconds 400
        Check (LogLacks 'task finished: stopped') 'Esc held down stops nothing'
        if (-not (LogLacks 'task finished')) { Count-Slowly } else { Start-Sleep -Milliseconds 900 }
        Esc; Start-Sleep -Milliseconds 120; Esc
        Check (LogHas 'task finished: stopped' 5) 'Esc twice stops the work while another app has the keyboard'
    } else {
        Esc; Start-Sleep -Milliseconds 120; Esc; Start-Sleep -Milliseconds 700
        Check (LogLacks 'task finished: stopped') 'with the switch off, Esc twice is left alone'
        Check (LogHas 'task finished' 30) 'and the work finishes'
    }
}
Set-Setting 'esc_stops' $false

Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500; Set-Setting 'note_words' $true
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ the pill as a drop
$script:drop = $true
foreach ($look in 'dark', 'light') {
    $flick = Start-Flick ($base + @{ FLICK_THEME = $look })
    # Opened by hand it is ready to type. Once you go on with something else, it is a drop.
    Check ((Pill).width -eq 212) "Flick opens ready to type ($look)"
    [In]::Click(500, 250); Start-Sleep -Seconds 1
    Check ((Pill).width -le 60) "with nothing going on the pill is a drop ($look), $((Pill).width) wide"
    Shot "50-drop-$look"
    $h = Hit 'pill' 'Composer' 3
    if ($h) { [In]::Move($h.x, $h.y); Start-Sleep -Milliseconds 700 }
    Check ((Pill).width -eq 212) "pointing at it opens the whole pill ($look)"
    Shot "51-drop-open-$look"
    [In]::Move(500, 250); Start-Sleep -Milliseconds 700
    Check ((Pill).width -le 60) "and it closes again when you leave ($look)"
    if ($look -eq 'light') {
        $h = Hit 'pill' 'Composer' 3
        [In]::Move($h.x, $h.y); Start-Sleep -Milliseconds 600
        $h = Hit 'pill' 'Composer' 3
        [In]::Drag($h.x, $h.y, -900, 0); Start-Sleep -Milliseconds 500
        [In]::Move(500, 250); Start-Sleep -Milliseconds 900
        $h = Hit 'pill' 'Composer' 3
        Check ($h.x -lt 60) "in the left corner the drop stays in the corner, at $($h.x)"
        Shot '54-drop-left-light'
    }
    Composer
    Check ((Pill).width -eq 212) "the shortcut opens it to type ($look)"
    [In]::Type('slowly count')
    Mark
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
    $small = (Pill).width; $phase = Phase
    $results.Add("INFO while working ($look): $small wide, $phase")
    Shot "52-drop-working-$look"
    Check ($small -gt 150 -and $small -lt 300 -and $phase -eq 'Thinking') "the step fits in the compact pill ($look)"
    Check (LogHas 'task finished' 30) "the task ends ($look)"
    Start-Sleep -Milliseconds 700
    $results.Add("INFO its answer ($look): $((Pill).words) at $((Pill).width) wide")
    Check ((Pill).width -gt 120 -and (Pill).width -lt 400) "a short answer opens a bubble that fits it ($look)"
    Shot "53-drop-answer-$look"
    $end = (Get-Date).AddSeconds(25)
    while ((Get-Date) -lt $end -and (Pill).width -gt 60) { [In]::Move(500 + (Get-Random 5), 250); [In]::Nudge(); Start-Sleep -Milliseconds 400 }
    Check ((Pill).width -le 60 -and (Pill).words) "then it is a drop again and keeps the answer ($look)"
}
$script:drop = $false
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ reminders and jobs for a set time
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
$later = Join-Path (Split-Path $settingsFile) 'later.json'
Remove-Item $later -ErrorAction SilentlyContinue
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
Composer; Mark; [In]::Type('planning fixture, in 1 minute'); [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished' 20) 'a reminder and a job are planned'
Start-Sleep -Milliseconds 400; $said = (Pill).words
Check ($said -match 'Drink some water: (today|tomorrow) at \d\d:\d\d \(a reminder\)' -and $said -match 'Reports: every weekday at 09:00 \(a job\)') "it tells what is planned ($($said -replace '\s+', ' '))"
Mark; $clock = [Diagnostics.Stopwatch]::StartNew()
$rang = LogHas 'planned: a reminder' 75
Check ($rang -and [In]::Shown('Flick note')) "the reminder comes at its minute, after $([math]::Round($clock.Elapsed.TotalSeconds)) s"
Shot '60-reminder'
Check ((LogHas 'planned: a job' 20) -and (LogHas 'task finished' 20)) 'the job starts by itself once Flick is free'
Check ((Get-Content $later -Raw | ConvertFrom-Json).Count -eq 1) 'what is done is off the list, and what comes again stays'
# One whose time went by while Flick was off is offered, not done.
Stop-Process -Id $flick.Id -Force; Start-Sleep -Milliseconds 500
$minutes = [int64](([datetime]::Now - [datetime]'1970-01-01').TotalMinutes) - 45
Set-Content $later (ConvertTo-Json -InputObject @(@{ say = 'Open mail'; task = 'open my mail'; at = $minutes; every = 'once'; day = 1 }) -Compress)
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
Check (LogHas 'planned: a job, late' 15) 'a job whose time went by is noticed'
Start-Sleep -Milliseconds 600; $p = Pill
Check ($p.draft -eq 'open my mail' -and (LogLacks 'task finished')) "and is only laid ready ($($p.draft))"
Shot '61-late'
Remove-Item $later -ErrorAction SilentlyContinue
Stop-Process -Id $flick.Id -Force; Start-Sleep -Milliseconds 500
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })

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
Finish

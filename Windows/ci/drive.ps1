# Installs the built Flick.exe on a CI runner, drives it with real input, takes screenshots
# and checks what happened. The provider is Flick's fake agent: nothing here signs in,
# sends a message or changes anything outside the runner.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }

# ------------------------------------------------------------------ install
$quietNoLaunch = @{ FLICK_NO_LAUNCH = '1' }
# A copy that fails its own check must not leave anything behind on a clean PC.
$code = Run-Exe $Exe @('--quiet') ($quietNoLaunch + @{ FLICK_TEST_INSTALL_FAIL = 'staged' })
Check ($code -eq 3) 'a broken copy reports a failed install'
Check (-not (Test-Path $installDir) -and -not (Test-Path $menuLink) -and -not (Test-Path $uninstallKey)) 'a failed first install leaves nothing behind'

# Flick Beta 3, the earlier Python build, used the same folder under another Installed apps
# entry. Lay out what it left, so the install has to take its place.
$beta3Key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\FlickDesktop'
New-Item -ItemType Directory -Force -Path (Join-Path $installDir 'runtime') | Out-Null
'old' | Set-Content (Join-Path $installDir 'runtime\python.exe')
foreach ($f in 'Flick.exe', 'Uninstall.exe', 'Start here.txt', 'Flick-LICENSE.txt') { 'old' | Set-Content (Join-Path $installDir $f) }
New-Item -Path $beta3Key -Force | Out-Null
Set-ItemProperty -Path $beta3Key -Name DisplayName -Value 'Flick'
$code = Run-Exe $Exe @('--quiet') $quietNoLaunch
Check ($code -eq 0) 'installer exits cleanly'
Check (-not (Test-Path $beta3Key)) 'Beta 3''s Installed apps entry is gone'
Check (-not (Test-Path (Join-Path $installDir 'runtime')) -and -not (Test-Path (Join-Path $installDir 'Uninstall.exe')) -and -not (Test-Path (Join-Path $installDir 'Start here.txt'))) 'Beta 3''s files are gone'
Check (Test-Path $installed) 'installs to %LOCALAPPDATA%\Programs\Flick'
Check (Test-Path $menuLink) 'adds a Start menu entry'
$un = Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue
Check ($null -ne $un -and $un.UninstallString -match '--uninstall') 'adds an Installed apps entry with an uninstaller'
Check ((RunValue) -match [regex]::Escape($installed)) 'starts at sign-in from the installed copy'
# Windows gets round to this list minutes after signing in, which on a fresh runner is in the middle of these checks.
$atSignIn = RunValue
Remove-ItemProperty $runKey -Name Flick
$version = (& $installed --version | Out-String).Trim()
Check ($version -match '^Flick \d+\.\d+\.\d+$') "the installed copy runs ($version)"
$desktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Flick.lnk'
Check (Test-Path $desktopLink) 'adds Flick to the desktop'
$raw = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($installed))
Check (-not ($raw -match 'VCRUNTIME140|MSVCP140|api-ms-win-crt')) 'runs on a PC without the Visual C++ runtime'
$sizeMB = [math]::Round((Get-Item $installed).Length / 1MB, 2)
$results.Add("INFO exe size $sizeMB MB")

if ($Exe.EndsWith('x64.exe')) {
    & "$PSScriptRoot/../VoicePack.ps1"
    $probe = Run-Exe $installed @('--voice-pack-check')
    Check ($probe -eq 0) 'x64 voice pack loads and computes a normalized speaker embedding'
}

$localSpeech = Run-Exe $installed @('--local-speech-check')
if ($localSpeech -eq 0) { $results.Add('INFO loaded Windows local dictation grammar') }
elseif ($localSpeech -eq 2) { $results.Add('INFO no usable Windows dictation grammar on this runner') }
else { Check $false "local dictation probe failed ($localSpeech)" }

# Updates: mark the installed program so it can be told apart from the new one, then make
# the update fail before and after the swap. The marked program must come back each time.
Add-Content -Path $installed -Value 'FLICK-CI-OLD-COPY' -Encoding Ascii
$oldHash = (Get-FileHash $installed).Hash
foreach ($stage in 'staged', 'placed') {
    $code = Run-Exe $Exe @('--quiet') ($quietNoLaunch + @{ FLICK_TEST_INSTALL_FAIL = $stage })
    Check ($code -eq 3) "a failed update ($stage) reports failure"
    Check ((Get-FileHash $installed).Hash -eq $oldHash) "a failed update ($stage) puts the old program back"
    Check (-not (Test-Path (Join-Path $installDir 'Flick.new.exe')) -and -not (Test-Path "$installed.old")) "a failed update ($stage) cleans up its copies"
    Check ((Test-Path $menuLink) -and (Test-Path $uninstallKey)) "a failed update ($stage) keeps Flick registered"
}
$code = Run-Exe $Exe @('--quiet') $quietNoLaunch
Check ($code -eq 0 -and (Get-FileHash $installed).Hash -eq (Get-FileHash $Exe).Hash) 'a good update replaces the program'
Check (-not (Test-Path "$installed.old")) 'a good update removes the backup'

Set-Setting 'welcomed' $false
Set-Setting 'auto_access' $false   # as someone who chose to be asked about each app

# ------------------------------------------------------------------ text loop, dark
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Check (-not $flick.HasExited) 'Flick starts and stays running'
Check (LogHas 'starting') 'Flick logs its start'
Check ($null -ne (Hit 'settings' 'SetupDone' 5)) 'first run opens setup'
Shot '01-first-run-setup-dark'
Check (Press 'settings' 'SetupDone') 'finish setup'
Check (Focus-Composer) 'the pill is ready to type in after setup'
Check ($null -eq (Hit 'settings' 'SetupDone' 1)) 'the setup box has gone'
Shot '01b-after-setup'

# ------------------------------------------------------------------ only you dismiss it
[In]::Type('half a thought')
[In]::Click(60, 400)
Start-Sleep -Seconds 6
$s = Pill
Check ($s.visible -and $s.draft -eq 'half a thought') 'looking elsewhere leaves the pill and the draft'
Check ([In]::Front() -ne 'Flick pill') 'the other app has the keyboard'
Check ((Focus-Composer) -and (Pill).draft -eq 'half a thought') 'one click goes back to typing'
[In]::Chord([uint16[]]@(0x1B))
for ($i = 0; $i -lt 15 -and (Pill).visible; $i++) { Start-Sleep -Milliseconds 200 }
Check (-not (Pill).visible) 'Escape hides the pill'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 700
Check ((Pill).visible -and (Pill).draft -eq 'half a thought' -and [In]::Front() -eq 'Flick pill') 'the shortcut brings it back with the draft'
Check (Press 'pill' 'Close') 'the close button can be pressed'
Check (-not (Pill).visible) 'one press closes the pill'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27))
Start-Sleep -Milliseconds 65
[In]::Chord([uint16[]]@(0x1B))
Start-Sleep -Milliseconds 65
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27))
Start-Sleep -Milliseconds 500
Check (Focus-Composer) 'reopen during exit restores focus'
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x2E))
Shot '01b-reopened'

# ------------------------------------------------------------------ settings
Check (Settings-Box) 'open settings from the pill'
[In]::Click(60, 400)
Start-Sleep -Milliseconds 500
Check ($null -ne (Hit 'settings' 'Back' 2)) 'settings stay open while you look elsewhere'
Shot '01c-settings-dark'
$toggle = Hit 'settings' 'Option(403)' 3
if ($toggle) {
    $frames = foreach ($frame in 0..8) { New-Object System.Drawing.Bitmap 100,64 }
    [In]::Click($toggle.x,$toggle.y)
    foreach ($bmp in $frames) {
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen(($toggle.x+143), ($toggle.y-32), 0, 0, $bmp.Size)
        $g.Dispose()
        Start-Sleep -Milliseconds 25
    }
    for ($i=0; $i -lt $frames.Count; $i++) {
        $frames[$i].Save((Join-Path $Out "motion-$i.png"),[System.Drawing.Imaging.ImageFormat]::Png)
        $frames[$i].Dispose()
    }
    Start-Sleep -Milliseconds 300
    Check (Press 'settings' 'Option(403)') 'turn the private session off again'
} else { Check $false 'the private session switch is available' }
Check (Press 'settings' 'Page(2)') 'open voice preferences'
Check (Press 'settings' 'Option(406)') 'switch to local dictation'
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).offline -eq $true) 'local dictation preference persists'
Shot '01d-voice-dark'
Check (Press 'settings' 'Option(406)') 'restore online speech'
Check (Press 'settings' 'Page(3)') 'open agent preferences'
Shot '01e-agent-dark'
Check (Press 'settings' 'Page(4)') 'open memory'
Shot '01f-library'
Check (Press 'settings' 'NewNote') 'start a local note in the pill'
Check ($null -eq (Hit 'settings' 'Back' 1)) 'settings make way for the pill'
[In]::Type('I prefer short replies')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 450
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).memories -contains 'I prefer short replies') 'a user note is saved locally'
Shot '01f-brief-reply'
Check (Settings-Box 4) 'reopen memory'
Check (Press 'settings' 'NewRoutine') 'start a named shortcut'
[In]::Type('Morning to open Notepad and open YouTube')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 500
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).routines[0].apps.Count -eq 2) 'shortcut saves two launch steps without running them'
Check ($null -eq (Hit 'pill' 'ClearHint' 1)) 'the example goes once the shortcut is saved'
Check (Settings-Box 4) 'inspect saved entries'
Shot '01f-saved'
Check (Press 'settings' 'Back') 'close settings'
Composer
[In]::Type('Show a popup saying Review the draft')
[In]::Chord([uint16[]]@(0x0D))
Shot '01g-popup'
Check ([In]::Apart('Flick note', 'Flick pill', 16)) 'the pill leaves the pop-up note clear'
Composer
[In]::Type('Dismiss popup')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 400
Composer
Check ($null -eq (Hit 'pill' 'Send' 2)) 'Send is off while the box is empty'
[In]::Type('Open Notepad and type hello from Flick')
Check ($null -ne (Hit 'pill' 'Send' 3)) 'Send turns on once there is text'
Shot '02-typed-dark'
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=false scope=true') 'asks before opening an app'
Shot '03-approval-open-dark'
Mark
Check (Press 'pill' 'Allow') 'Always allow can be pressed'
Check (LogHas 'approval answered: allow=true' 5) 'the press answers the prompt'
for ($i = 0; $i -lt 4; $i++) {
    # Only a prompt drawn after the last press counts.
    if (Hit 'pill' 'Allow' 4 $script:pressed) { Shot "04-approval-step-$i-dark"; Press 'pill' 'Allow' $script:pressed | Out-Null }
}
Check (LogHas 'task finished: verified' 30) 'Notepad task is verified from what Flick saw'
Shot '05-done-dark'
Check ([In]::Front() -ne 'Flick pill') 'the pill leaves the keyboard with your app'
Start-Sleep -Seconds 6
Check ((Pill).visible -and (Pill).words -ne '') 'the result stays until you dismiss it'
Check ($null -ne (Get-Process notepad -ErrorAction SilentlyContinue)) 'Notepad really opened'
# What really landed in the document, not what anyone says did.
$want = 'Hello from Flick: "100% (caf' + [char]0xE9 + ')" ' + [char]0x2713 + ' ' + [char]::ConvertFromUtf32(0x1F600)
$results.Add("INFO after typing: front '$([In]::Front())', keyboard in '$([In]::Focus())'")
$typed = Notepad-Text
$results.Add("INFO Notepad holds: $typed")
Check ($typed.Trim() -ceq $want) 'every character typed into Notepad is the right one'
# Several lines, typed the moment everything was selected. Return used to arrive with Ctrl still down, and the lines ran together.
Composer
[In]::Type('typing fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
$whole = LogHas 'task finished:' 60
$typing = Get-Content (Join-Path $env:TEMP 'flick-typing.log') -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
$right = ([regex]::Matches("$typing", '== ok=true')).Count
if ($right -ne 8) { $results.Add("INFO typing: $typing") }
Check ($whole -and $right -eq 8) "lists typed over each other keep every line ($right of 8)"
Kill-Notepad

# ------------------------------------------------------------------ Send waits, Deny stops it
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'Send waits for approval'
Start-Sleep -Milliseconds 600
Shot '06-send-approval-dark'
Mark
Check (Press 'pill' 'Deny') 'Deny can be pressed'
Check (LogHas 'approval answered: allow=false' 5) 'Deny answers the prompt'
Check (LogHas 'task finished: blocked' 20) 'Deny stops the step and the result says so'
Shot '07-denied-dark'

# ------------------------------------------------------------------ an allowed send is remembered
# Nothing is really sent: the fake presses a Send that Notepad doesn't have.
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'a send asks while none is remembered'
Check (Press 'pill' 'Allow') 'Always allow can be pressed for a send'
Check (LogHas 'approval answered: allow=true' 5) 'allowing the send answers the prompt'
Check (LogHas 'task finished' 20) 'the allowed send finishes'
Check ((Get-Content $settingsFile -Raw) -match 'allow\|send\|notepad') 'the allowed send is saved for Notepad'
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval remembered: allow|send|notepad' 20) 'the next send in Notepad goes without asking'
Check (LogHas 'task finished' 20) 'the remembered send finishes'
Check (LogLacks 'approval asked') 'the remembered send asks nothing'

# ------------------------------------------------------------------ drawing is measured, not assumed
$canvas = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'canvas.ps1') -PassThru
# It takes the keyboard when it opens, which is slow on ARM, so the pill has to come after it.
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Canvas')) { Start-Sleep -Milliseconds 250 }
Check ([In]::Shown('Flick Canvas')) 'the drawing window opens'
Start-Sleep -Seconds 1
Composer
[In]::Type('drawing fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
for ($i = 0; $i -lt 3; $i++) { if (Hit 'pill' 'Allow' 3 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Check (LogHas 'task finished: reported' 30) 'strokes that drew and one that drew nothing are told apart'
Shot '07b-drawing'
Stop-Process -Id $canvas.Id -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ every kind of control, judged by what reached it
$heard = Join-Path $env:TEMP 'flick-controls.json'; Remove-Item $heard -ErrorAction SilentlyContinue
$panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'controls.ps1'), '-Log', $heard -PassThru
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Controls')) { Start-Sleep -Milliseconds 250 }
Start-Sleep -Seconds 1
Composer
[In]::Type('controls fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
for ($i = 0; $i -lt 3; $i++) { if (Hit 'pill' 'Allow' 3 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Check (LogHas 'task finished: reported' 40) 'the controls task finishes, and a missing option lists the real ones'
Shot '07b2-controls'
$got = if (Test-Path $heard) { Get-Content $heard -Raw | ConvertFrom-Json } else { $null }
$results.Add("INFO the controls heard: $(if ($got) { $got | ConvertTo-Json -Compress })")
Check ($got.size -eq 'Extra Large') 'a drop-down takes the option asked for'
Check ($got.agree -eq $true) 'a checkbox is switched on'
Check ($got.volume -eq 40) 'a slider goes to the number asked for'
Check ($got.opened -eq 'beta.txt') 'a double click opens the item'
Check ($got.key -eq 'multiply') 'the multiply key answers to its symbol'
Check ($got.menu -eq 'Archive') 'a right click opens the menu and its item is chosen'
function Body([string]$path) { if (Test-Path $path) { (Get-Content $path -Raw).Trim() } else { '(no such file)' } }
# A dialog that is only about to open, in the same batch as the keys that open it. Saving over a file asks first.
$folder = Join-Path $env:TEMP 'flick saved here'; Remove-Item $folder -Recurse -ErrorAction SilentlyContinue
New-Item -ItemType Directory $folder | Out-Null
$plum = Join-Path $folder 'plum.txt'; Remove-Item (Join-Path $env:TEMP 'flick-saving.log') -ErrorAction SilentlyContinue
Composer
[In]::Type('saving fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
# It may have been let into this window already, and then the first question is the one about replacing.
if ((LogHas 'approval asked' 40) -and (LogHas 'approval asked: confirm=false' 1)) { Press 'pill' 'Allow' $script:pressed | Out-Null }
$asked = LogHas 'approval asked: confirm=true' 30
Shot '07b3-replace'
$results.Add("INFO saving: $(Get-Content (Join-Path $env:TEMP 'flick-saving.log') -Raw -ErrorAction SilentlyContinue)")
Check ((Body $plum) -eq 'save 1') 'a new file is saved into the folder named, in one go with the dialog'
Check $asked 'saving over a file asks first'
Check (Press 'pill' 'Deny' $script:pressed) 'the question can be denied'
Check (LogHas 'task finished: blocked' 20) 'a denied replacement stops there'
Check ((Body $plum) -eq 'save 1') 'the file that was there is unchanged'
Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ files by name
$names = Join-Path $env:TEMP 'flick names'; Remove-Item $names -Recurse -ErrorAction SilentlyContinue
New-Item -ItemType Directory (Join-Path $names 'Old') -Force | Out-Null
foreach ($n in 'a.txt', 'b.txt', 'words.md') { Set-Content (Join-Path $names $n) $n }
Set-Content (Join-Path $names 'tool.cmd') ('echo ran > "' + (Join-Path $names 'ran.txt') + '"')
# As Windows comes: the endings it knows are hidden.
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' HideFileExt 1
$fileLog = Join-Path $env:TEMP 'flick-files.log'; Remove-Item $fileLog -ErrorAction SilentlyContinue
Composer
[In]::Type('files fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
$end = (Get-Date).AddSeconds(75)
while ((Get-Date) -lt $end -and -not (Test-Path $fileLog)) { if (Hit 'pill' 'Allow' 1 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Shot '07b4-files'
$results.Add("INFO files: $(Get-Content $fileLog -Raw -ErrorAction SilentlyContinue)")
$there = @(Get-ChildItem $names | ForEach-Object Name | Sort-Object)
$results.Add("INFO folder holds: $($there -join ', ')")
Check (($there -contains 'renamed.txt') -and ($there -notcontains 'a.txt') -and ($there -notcontains 'renamed.txt.txt')) 'a file is renamed, with its hidden ending kept right'
Check ((Body (Join-Path $names 'b.txt')) -eq 'b.txt' -and (Body (Join-Path $names 'renamed.txt')) -eq 'a.txt') 'a rename never goes over another file'
Check (($there -contains 'New') -and ($there -notcontains 'Old')) 'a folder is renamed'
Check ($null -ne (Get-Process notepad -ErrorAction SilentlyContinue)) 'a file opens in the app that was named'
Check ($there -notcontains 'ran.txt') 'a file that would run is left alone'
Kill-Notepad

# ------------------------------------------------------------------ search, and a spent allowance
Composer
[In]::Type('look up a quiet walk')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'a searched answer is an answer'
Shot '07c-searched-answer'
Composer
[In]::Type('use up the allowance')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'allowance spent; request kept' 20) 'a spent allowance keeps the request'
Start-Sleep -Milliseconds 500
Shot '07d-allowance-spent'
Check ($null -ne (Hit 'pill' 'Resume' 5)) 'the kept request can be resumed'
Mark
Check (Press 'pill' 'Resume') 'Resume can be pressed'
Check (LogHas 'allowance spent; request kept' 20) 'resuming tries the kept request again'

# ------------------------------------------------------------------ Stop and pause
Composer
[In]::Type('count slowly')
Mark
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 1
Shot '08-working-dark'
$sizes = foreach ($i in 0..11) { $s = Pill; "$($s.width)x$($s.height) $($s.title)"; Start-Sleep -Milliseconds 250 }
$results.Add("INFO working pill: $(($sizes | Select-Object -Unique) -join ', ')")
Check (@($sizes | Select-Object -Unique).Count -eq 1 -and $sizes[0] -match 'x48 Working') 'the working pill keeps one shape and says only that it is working'
$grip = Hit 'pill' 'Composer' 2
if ($grip) { [In]::Drag($grip.x,$grip.y,-145,174) }
$moved = Hit 'pill' 'Composer' 2
Check ($grip -and $moved -and ($moved.y - $grip.y) -gt 160 -and ($grip.x - $moved.x) -gt 130) 'the working pill follows a diagonal drag'
Shot '08b-moved'
if ($moved) { [In]::Drag($moved.x,$moved.y,90,(38-$moved.y)) }
$docked = Hit 'pill' 'Composer' 2
Check ($docked -and $docked.y -lt 36 -and $docked.y -gt 18) 'letting go near the top docks the pill'
Shot '08c-docked'
Check (Press 'pill' 'Composer') 'one click on the working pill opens typing'
$s = Pill
Check ($s.typing -and $s.title -match 'Working' -and [In]::Front() -eq 'Flick pill') 'the typing row opens under the task'
Shot '08d-typing-while-working'
Check (Press 'pill' 'Close') 'close the typing row'
$s = Pill
Check ($s.visible -and -not $s.typing -and $s.title -match 'Working') 'closing the row leaves the task and its pill'
Mark
$pause = Hit 'pill' 'Pause' 3
if ($pause) { [In]::Drift($pause.x,$pause.y,6,3) }
Check (LogHas 'task finished: stopped' 15) 'Pause works first time, even when the hand moves'
Start-Sleep -Milliseconds 500
$s = Pill
Check ($s.title -eq 'Paused' -and $null -ne (Hit 'pill' 'Resume' 2)) 'the pill says it is paused'
$after = Hit 'pill' 'Composer' 2
Check ($after -and $docked -and [Math]::Abs($after.y - $docked.y) -lt 3) 'pressing a button never moves the pill'
Shot '09-paused-dark'
Check (Press 'pill' 'Composer') 'type directly in the paused pill'
Shot '09b-inline'
Check (Press 'pill' 'Close') 'collapse the typing row without submitting'

# Words typed before the task can take them are kept and used.
Composer
[In]::Type('count slowly')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 1
Mark
Check (Press 'pill' 'Stop') 'Stop can be pressed'
Check (LogHas 'task finished: stopped' 15) 'Stop works first time'
Start-Sleep -Milliseconds 400
$s = Pill
Check ($s.visible -and $s.title -eq 'Stopped') 'the pill stays after Stop'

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
Check ($s.place -eq 1 -and $s.title -match 'Working') 'it is as it was left, still working'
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
    if ($look -eq 'light') { $flick = Start-Flick ($base + @{ FLICK_THEME = 'light' }) }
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
    Check ((Pill).note -eq 1) "pointing at a number opens it ($look)"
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
    Composer
    [In]::Type('clear the numbers')
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 500
    Check (@((Pill).notes).Count -eq 0) "and they can be cleared ($look)"
}
Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue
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

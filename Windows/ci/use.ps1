# Everyday use: setup, settings, typed requests, controls, files, Stop and pause.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
Install-Flick
Set-Setting 'welcomed' $false
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
function Pill-Element() {
    $byClass = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ClassNameProperty, 'Flick.Pill')
    $all = [System.Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byClass)
    return @($all | Where-Object { $_.Current.ProcessId -eq $flick.Id -and $_.Current.Name -like 'Flick pill*' })[0]
}
function Pill-Name() { (Pill-Element).Current.Name }
function Pill-Children() { (Pill-Element).FindAll('Children', [System.Windows.Automation.Condition]::TrueCondition) }
function Press-Accessible([string]$name) {
    $button = @(Pill-Children | Where-Object { $_.Current.Name -eq $name })[0]
    if (!$button) { return $false }
    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    return $true
}


# ------------------------------------------------------------------ text loop, dark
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
[In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 400
Check (-not (Pill).visible) 'Escape hides the pill'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 700
Check ((Pill).visible -and (Pill).draft -eq 'half a thought' -and [In]::Front() -eq 'Flick pill') 'the shortcut brings it back with the draft'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 350
Check ((Pill).visible -and (Pill).draft -eq 'half a thought' -and [In]::Front() -eq 'Flick pill') 'pressing the shortcut again keeps the draft ready to edit'
Check (Press 'pill' 'Close') 'the close button can be pressed'
Check (Soon { -not (Pill).visible }) 'one press closes the pill'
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
for ($i = 0; $i -lt 40 -and ((Hit 'settings' 'Back' 1) -or [In]::Front() -ne 'Flick pill'); $i++) { Start-Sleep -Milliseconds 100 }
Check ($null -eq (Hit 'settings' 'Back' 1) -and [In]::Front() -eq 'Flick pill') 'settings make way for the pill'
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
Check (LogHas 'task finished: verified' 40) 'Notepad task is verified from what Flick saw'
Check (LogLacks 'approval asked') 'opening an app and typing in it asks nothing'
Shot '05-done-dark'
Check ([In]::Front() -ne 'Flick pill') 'the pill leaves the keyboard with your app'
Start-Sleep -Seconds 6
Check ((Pill).visible -and (Pill).words -ne '') 'the result stays until you dismiss it'
Check ($null -ne (Get-Process notepad -ErrorAction SilentlyContinue)) 'Notepad really opened'
# What really landed in the document, not what anyone says did.
$want = 'Hello from Flick: "100% (caf' + [char]0xE9 + ')" ' + [char]0x2713 + ' ' + [char]::ConvertFromUtf32(0x1F600)
$typed = Notepad-Text
$results.Add("INFO Notepad holds: $typed")
Check ($typed.Trim() -ceq $want) 'every character typed into Notepad is the right one'
Kill-Notepad
# What belongs on a new page doesn't land in the old one, a list written over older words keeps its lines, and nothing is
# typed into a question that comes up.
$note = Join-Path $env:TEMP 'flick-list.txt'; Set-Content $note 'old words' -NoNewline
Start-Process notepad $note; Start-Sleep -Seconds 2
Composer; Mark; [In]::Type('pages fixture'); [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished' 40) 'the task of several pages ends'
Shot '05b-pages'
$pages = Join-Path $env:TEMP 'flick-pages.log'; Copy-Item $pages $Out -ErrorAction SilentlyContinue
$parts = @((Get-Content $pages -Raw) -split '== ok=' | Where-Object { $_ })
Check ($parts.Count -eq 3 -and $parts[0] -match 'A page of its own' -and $parts[0] -notmatch 'old words.*A page|A page.*old words') 'the new page holds its own words and no others'
if ([In]::Front() -eq 'Notepad') {
    Check ($parts[2] -match 'a question came up first') 'Flick sees the question and types nothing into it'
    [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 500
    $kept = (Notepad-Text).Trim() -replace "`r`n?", "`n"
    $results.Add("INFO the list holds: $($kept -replace "`n", ' / ')")
    Check ($kept -ceq "Milk`nEggs`nBread") 'the list keeps its lines and nothing of the older words'
} else { Check ((Notepad-Text).Trim() -ceq 'Another page') 'the next page holds its own words as well' }
Check ((Get-Content $note -Raw) -ceq 'old words') 'the file they had open is as it was'
Kill-Notepad

# ------------------------------------------------------------------ for those who want to be asked about each app
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
Set-Setting 'auto_access' $false
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
foreach ($answer in 'Deny', 'Allow') {
    Composer
    [In]::Type('Open Notepad and type hello from Flick')
    Mark
    [In]::Chord([uint16[]]@(0x0D))
    Check (LogHas 'approval asked: confirm=false scope=true') "asks before opening an app ($answer)"
    Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'and opens nothing until it is answered'
    if ($answer -eq 'Deny') {
        Shot '05b-ask-app'
        Check (Press 'pill' 'Deny') 'it can be turned down'
        Check (LogHas 'task finished: blocked' 20) 'then nothing is done'
        Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'and Notepad never opened'
    } else {
        Mark
        Check (Press 'pill' 'Allow') 'Allow can be pressed'
        Check (LogHas 'approval answered: allow=true' 5) 'the press answers the prompt'
        for ($i = 0; $i -lt 4; $i++) { if (Hit 'pill' 'Allow' 3 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
        Check (LogHas 'task finished: verified' 30) 'and the task is done'
    }
}
Kill-Notepad
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
Set-Setting 'auto_access' $true
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ Send waits, Deny stops it
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'Send waits for approval'
Start-Sleep -Milliseconds 600
Shot '06-send-approval-dark'
Mark
$buttons = @(Pill-Children | ForEach-Object { $_.Current.Name })
Check ("Don’t" -in $buttons -and 'Allow' -in $buttons -and (Pill).question -in $buttons) 'UI Automation can read the question and both answers'
$declined = Press-Accessible "Don’t"
Check $declined 'UI Automation can decline'
if (!$declined) { Press 'pill' 'Deny' | Out-Null }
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
Start-Sleep -Milliseconds 600
$allowed = Press-Accessible 'Allow'
Check $allowed 'UI Automation can allow one step'
if (!$allowed) { Press 'pill' 'Allow' | Out-Null }
Check (LogHas 'task finished' 20) 'the one-time send finishes'
Check ((Get-Content $settingsFile -Raw) -notmatch 'allow\|send\|notepad') 'Allow saves no rule'
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'the next send asks again'
Check (Press 'pill' 'Always') 'Always allow can be pressed for a send'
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
$asked = LogHas 'approval asked: confirm=true' 50
Shot '07b3-replace'
$results.Add("INFO saving: $(Get-Content (Join-Path $env:TEMP 'flick-saving.log') -Raw -ErrorAction SilentlyContinue)")
Check ((Body $plum) -eq 'save 1') 'a new file is saved into the folder named, in one go with the dialog'
Get-Content $log -Tail 40 -ErrorAction SilentlyContinue | Select-String 'a step (waited|gave up)' | ForEach-Object { $results.Add("INFO $($_.Line)") }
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
# With no other AI on the PC the button leads to where one is chosen.
Check (Press 'pill' 'CarryOn') 'there is a way to go on with another AI'
Check ($null -ne (Hit 'settings' 'Model' 8)) 'and with none on the PC it leads to where one is chosen'
Shot '07d2-choose-another'
Press 'settings' 'Back' | Out-Null
foreach ($n in 1, 2) {
    $ais = @(@{ id = 'opencode'; name = 'OpenCode'; state = 'Ready'; detail = ''; models = @(@{ id = 'tiny'; name = 'Tiny'; efforts = @(); tools = $false }, @{ id = 'other/model'; name = 'Other'; efforts = @(); tools = $true }) },
             @{ id = 'server'; name = 'LM Studio'; state = 'Ready'; detail = ''; server_url = 'http://127.0.0.1:1234/v1'; models = @(@{ id = 'other/model'; name = 'Local'; efforts = @(); tools = $true }) })[0..($n - 1)]
    Set-Setting 'provider' ''; Set-Setting 'model' ''; Set-Setting 'server_url' ''
    $flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_FAKE_AIS = (ConvertTo-Json -InputObject @($ais) -Depth 6 -Compress) })
    Composer; [In]::Type('use up the allowance'); Mark; [In]::Chord([uint16[]]@(0x0D))
    Check (LogHas 'AIs here: opencode Ready' 20) "$n other: what else is on the PC is looked for as soon as it is needed"
    Start-Sleep -Milliseconds 600; Shot "07e-carry-on-$n"
    Mark; Check (Press 'pill' 'CarryOn') "$n other: the button can be pressed"
    if ($n -eq 2) { Start-Sleep -Milliseconds 400; Shot '07f-carry-on-menu'; [In]::Chord([uint16[]]@(0x28)); [In]::Chord([uint16[]]@(0x28)); [In]::Chord([uint16[]]@(0x0D)) }
    Check (LogHas "carrying on with $(if ($n -eq 1) { 'opencode' } else { 'server' })" 10) "$n other: the one chosen takes over"
    Check (LogHas 'task finished: answer' 20) "$n other: and finishes the same request by itself"
    Start-Sleep -Milliseconds 600; Shot "07g-carried-on-$n"
}
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
Set-Setting 'provider' ''; Set-Setting 'model' ''; Set-Setting 'server_url' ''
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ Stop and pause
Composer
[In]::Type('count slowly')
Mark
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 1
Shot '08-working-dark'
$sizes = foreach ($i in 0..11) { $s = Pill; "$($s.width)x$($s.height) $($s.title)"; Start-Sleep -Milliseconds 250 }
$results.Add("INFO working pill: $(($sizes | Select-Object -Unique) -join ', ')")
Check (@($sizes | Select-Object -Unique).Count -eq 1 -and $sizes[0] -eq '212x32 Thinking') 'the working pill holds its shape while thinking'
Check ('Stop' -in @(Pill-Children | ForEach-Object { $_.Current.Name })) 'UI Automation finds Stop'
Check ((Pill-Name) -eq 'Flick pill · Thinking') 'UI Automation can read the same step'
Check (Soon { (Pill).title -eq 'Still thinking…' } 7) 'a long wait says Still thinking'
Check ((Pill-Name) -eq 'Flick pill · Still thinking…') 'UI Automation also gets the long wait'
Shot '08a-still-thinking'
$grip = Hit 'pill' 'Composer' 2
if ($grip) { [In]::Drag($grip.x,$grip.y,-145,-174) }
$moved = Hit 'pill' 'Composer' 2
Check ($grip -and $moved -and ($grip.y - $moved.y) -gt 160 -and ($grip.x - $moved.x) -gt 130) 'the working pill follows a diagonal drag'
Shot '08b-moved'
if ($moved) { [In]::Drag($moved.x,$moved.y,90,(38-$moved.y)) }
$docked = Hit 'pill' 'Composer' 2
Check ($docked -and $docked.y -lt 36 -and $docked.y -gt 18) 'letting go near the top docks the pill'
Shot '08c-docked'
Check (Press 'pill' 'Composer') 'one click on the working pill opens typing'
$s = Pill
Check ($s.typing -and $s.title -eq 'Still thinking…' -and [In]::Front() -eq 'Flick pill') 'the same pill accepts typing during work'
Shot '08d-typing-while-working'
Check (Press 'pill' 'Close') 'close the typing row'
$s = Pill
Check ($s.visible -and -not $s.typing -and $s.title -eq 'Still thinking…') 'closing the row leaves the task and its pill'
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
$beforeEdit = Hit 'pill' 'Stop' 3
Check (Press 'pill' 'Composer') 'open a correction while running'
$draft = 'make it shorter'
if (Focus-Composer) { [In]::Type($draft) }
Check (Soon { (Pill).draft -ceq $draft }) 'the correction is still unsent'
$send = Hit 'pill' 'Send' 2
$cancel = Hit 'pill' 'Stop' 2
Check ($beforeEdit -and $send -and $cancel -and $send.x -lt $cancel.x -and
    $beforeEdit.x -eq $cancel.x -and $beforeEdit.y -eq $cancel.y) 'Stop stays in place beside Add to task'
$buttons = @(Pill-Children | Where-Object { $_.Current.IsEnabled })
$stopButton = @($buttons | Where-Object { $_.Current.Name -eq 'Stop' })
$addButton = @($buttons | Where-Object { $_.Current.Name -like 'Add to task *' })
Check ($stopButton.Count -eq 1 -and $addButton.Count -eq 1 -and
    $addButton[0].Current.BoundingRectangle.Right -le $stopButton[0].Current.BoundingRectangle.Left) 'UI Automation exposes distinct Stop and Add to task buttons'
if ($cancel -and $send -and [In]::Front() -eq 'Flick pill') {
    foreach ($name in 'Stop','Add to task *') {
        [In]::Chord([uint16[]]@(0x09))
        Check (Soon { @(Pill-Children | Where-Object { $_.Current.HasKeyboardFocus -and $_.Current.Name -like $name }).Count -eq 1 } 2) "Tab reaches $name"
    }
    Shot '09c-correction'
} else { Check $false 'the running editor has the keyboard and both buttons' }
Mark
Check (Press 'pill' 'Stop') 'Stop can be pressed'
Check (LogHas 'task finished: stopped' 15) 'Stop works first time'
Start-Sleep -Milliseconds 400
$s = Pill
Check ($s.visible -and $s.title -eq 'Stopped') 'the pill stays after Stop'
Check ($s.draft -ceq $draft -and (LogCount 'task finished: stopped') -eq 1) 'Stop leaves the correction unsent and cancels once'
Finish

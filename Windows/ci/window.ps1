# Opening Flick brings the pill, as on the Mac: from Start, from its taskbar button, and by opening it again.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '69-window-stopped' 0; break }
$script:opening = $true
Check ((Run-Exe $Exe @('--quiet') @{ FLICK_NO_LAUNCH = '1' }) -eq 0) 'Flick installs'
Set-Setting 'welcomed' $true
Set-Setting 'nook_allowed' $false
Set-Setting 'auto_access' $true
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
# Waits for something in the state Flick writes down.
function Until([scriptblock]$so, [int]$seconds = 8) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { $s = Pill; if ($s -and (& $so $s)) { return $true }; Start-Sleep -Milliseconds 120 }
    return $false
}
function Away() { [In]::Chord([uint16[]]@(0x1B)); Until { param($s) -not $s.visible } | Out-Null }
function Came() { Until { param($s) $s.visible -and @($s.pill | Where-Object act -eq 'Field').Count -eq 1 } }

# Whether it was left out or put away last time, opening Flick shows it.
foreach ($open in $false, $true) {
    Set-Setting 'pill_open' $open
    $flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
    Check (Came) "opening Flick brings the pill (last time it was $(if ($open) { 'out' } else { 'put away' }))"
    Check ([In]::Home() -eq 'down') 'and it is a button on the taskbar, with no window'
}
Check (@($(Pill).pill | Where-Object act -eq 'OpenSettings').Count -eq 1) 'Settings are on the pill'
Shot '60-pill-opened'

Away
Check (-not (Pill).visible) 'Escape puts it away'
[In]::Taskbar()
Check ((Came) -and [In]::Home() -eq 'down') 'the taskbar button brings it back, and no window'
Away
Start-Process $installed | Out-Null
Check (Came) 'and so does opening Flick again'
Start-Sleep -Seconds 1
Check (@(Get-CimInstance Win32_Process -Filter "Name = 'Flick.exe'" | Where-Object ParentProcessId -ne $flick.Id).Count -eq 1) 'with one Flick running'

# Windows starts what is on its sign-in list minutes late, when Flick may be open already.
Away
Start-Process $installed -ArgumentList '--login' | Out-Null
Start-Sleep -Seconds 3
Check (-not (Pill).visible) 'a late start at sign-in does not bring it up'

# Asked and answered in the pill.
[In]::Taskbar(); Came | Out-Null
[In]::Type('What can you do?')
Check (Until { param($s) $s.draft -eq 'What can you do?' }) 'typing goes into the pill'
Shot '61-pill-typed'
Mark; [In]::Chord([uint16[]]@(0x0D)); Shot '62-pill-sent' 150
Check (LogHas 'task finished: answer' 30) 'it answers'
Check (Until { param($s) $s.words }) 'and the answer is in the pill'
Shot '63-pill-answer'

# A job in another app.
Composer
[In]::Type('open notepad and say hello')
Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: verified' 40) 'a job in another app is done'
Check (Until { param($s) $s.visible }) 'and the pill is there over that app'
Shot '64-pill-over-app'
Kill-Notepad

[In]::Taskbar(); Came | Out-Null
Check ((Press 'pill' 'OpenSettings') -and $null -ne (Hit 'settings' 'Back' 4)) 'Settings open from the pill'
Shot '66-pill-settings'
Check (Press 'settings' 'Back') 'and close'
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Came | Out-Null
Shot '67-pill-dark' 1200
Start-Sleep -Seconds 6
Shot '68-pill-dark-quiet'

# It rests when nothing moves.
$was = (Get-Process -Id $flick.Id).CPU; Start-Sleep -Seconds 5; $used = (Get-Process -Id $flick.Id).CPU - $was
$results.Add("INFO five idle seconds took $([math]::Round($used * 1000)) ms of the processor")
Check ($used -lt 0.75) 'and it rests when nothing moves'

# "Close window" on the taskbar ends it.
[In]::TaskbarClose()
Check ($flick.WaitForExit(6000)) 'closing it from the taskbar quits Flick'
Run-Exe $installed @('--uninstall', '--quiet') | Out-Null

$results | Set-Content (Join-Path $Out 'window.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

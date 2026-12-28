# Flick's window: it opens every time, on the taskbar, and a whole request can be made in it.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '69-window-stopped' 0; break }
$script:inWindow = $true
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
function To-Front() { if ([In]::Front() -ne 'Flick') { $h = Hit 'home' 'Field' 3; if ($h) { [In]::Click($h.x, $h.y); Start-Sleep -Milliseconds 500 } } }

# Somebody who had put the pill away saw nothing at all when they opened Flick.
foreach ($open in $false, $true) {
    Set-Setting 'pill_open' $open
    $flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
    Check ([In]::Home() -eq 'open') "opening Flick shows its window (the pill was $(if ($open) { 'out' } else { 'put away' }))"
    $flick.Refresh()
    Check ($flick.MainWindowTitle -eq 'Flick') 'and it is on the taskbar by its name'
}
Check (Until { param($s) @($s.home | Where-Object act -eq 'Field').Count -eq 1 }) 'the Mac-style pill is ready to type into'
Shot '60-window-light'
$short = [In]::HomeTall()
Check (@(0..4 | Where-Object { $null -ne (Hit 'home' "Bar($_)" 4) }).Count -eq 5) 'File, Edit, View, Window and Help can all be pressed'

# Opened a second time, it is the same one that comes.
[In]::HomeDown(); Start-Sleep -Milliseconds 500
Check ([In]::Home() -eq 'down') 'it goes down to the taskbar'
Start-Process $installed | Out-Null
for ($i = 0; $i -lt 30 -and [In]::Home() -ne 'open'; $i++) { Start-Sleep -Milliseconds 200 }
Check ([In]::Home() -eq 'open') 'and opening Flick again brings it back'
Start-Sleep -Seconds 1
Check (@(Get-CimInstance Win32_Process -Filter "Name = 'Flick.exe'" | Where-Object ParentProcessId -ne $flick.Id).Count -eq 1) 'with one Flick running'

# Windows starts what is on its sign-in list minutes late, when Flick may be open already.
[In]::HomeDown(); Start-Sleep -Milliseconds 500
Start-Process $installed -ArgumentList '--login' | Out-Null
Start-Sleep -Seconds 3
Check ([In]::Home() -eq 'down') 'a late start at sign-in does not bring it up'
Start-Process $installed | Out-Null; Start-Sleep -Milliseconds 1500

# Asked and answered in the window.
To-Front
[In]::Type('What can you do?')
Check (Until { param($s) $s.draft -eq 'What can you do?' -and -not $s.visible }) 'typing goes into the window, and there is no pill beside it'
Shot '61-window-typed'
Mark; [In]::Chord([uint16[]]@(0x0D)); Shot '62-window-sent' 150
Check (LogHas 'task finished: answer' 30) 'it answers'
Check (Until { param($s) $s.talk -eq 1 -and $s.words }) 'and the answer is in the window'
Shot '63-window-answer'
Check ([In]::HomeTall() -gt $short) 'the window makes room for the talk'

# A job in another app: the pill goes along, and the window has it all afterwards.
To-Front
[In]::Type('open notepad and say hello')
Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: verified' 40) 'a job in another app is done'
Check (Until { param($s) $s.visible -and -not $s.front }) 'and the pill is there over that app'
Shot '64-pill-over-app'
Start-Process $installed | Out-Null; Start-Sleep -Milliseconds 1500; To-Front
Check (Until { param($s) $s.front -and -not $s.visible -and $s.talk -eq 2 }) 'back in the window, the pill is gone and both requests are there'
Shot '65-window-both'
Kill-Notepad

# Settings, a new chat, small and dark.
To-Front
Check ((Press 'home' 'OpenSettings') -and $null -ne (Hit 'settings' 'Back' 4)) 'Settings open from the window'
Shot '66-window-settings'
Check (Press 'settings' 'Back') 'and close'
Check ((Until { param($s) -not $s.settings.Count }) -and [In]::Home() -eq 'open') 'back to the window'
Check ((Press 'home' 'NewChat') -and (Until { param($s) $s.talk -eq 0 })) 'a new chat starts empty'
Start-Sleep -Milliseconds 500
Check ([In]::HomeTall() -eq $short) 'and the window is short again'
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Shot '67-window-dark' 1200
[In]::HomeSize(440, 420); Start-Sleep -Seconds 1
$s = Pill
$box = @($s.home | Where-Object act -eq 'Field')[0]
Check ($box.x -lt 480 -and $box.y -lt 460) 'made small, everything is still inside'
Shot '68-window-small'

# It rests when nothing moves.
$was = (Get-Process -Id $flick.Id).CPU; Start-Sleep -Seconds 5; $used = (Get-Process -Id $flick.Id).CPU - $was
$results.Add("INFO five idle seconds took $([math]::Round($used * 1000)) ms of the processor")
Check ($used -lt 0.75) 'and it rests when nothing moves'

# × ends it.
$flick.Refresh(); [void]$flick.CloseMainWindow()
Check ($flick.WaitForExit(6000)) 'closing the window quits Flick'
Run-Exe $installed @('--uninstall', '--quiet') | Out-Null

$results | Set-Content (Join-Path $Out 'window.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

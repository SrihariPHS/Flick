# The person's own model server, from its address in Settings to a job done with it. Nothing in Flick is faked here:
# only the model behind the address has fixed answers.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$asked = Join-Path $env:TEMP 'asked.txt'
Set-Content $asked ''
$server = Start-Process pwsh -ArgumentList '-NoProfile', '-File', "$PSScriptRoot/server.ps1", '-Port', '8099', '-Log', $asked -WindowStyle Hidden -PassThru
Install-Flick
Set-Setting 'taskbar_asked' $true
Set-Setting 'sharp' $false
$flick = Start-Flick @{ FLICK_TEST_HITS = '1'; FLICK_THEME = 'dark' }

function Saved() { Get-Content $settingsFile -Raw | ConvertFrom-Json }
# The last row of the AI menu.
function Enter() { [In]::Hold(0x0D, 1); Start-Sleep -Milliseconds 100 }
function Open-Box([switch]$Setup) {
    if (!$Setup) { Settings-Box 3 | Out-Null }
    if (!(Press 'settings' 'Model')) { return $false }
    Shot 'ais-menu' 300
    [In]::Chord([uint16[]]@(0x26)); Enter
    for ($i = 0; $i -lt 30; $i++) { if ([In]::Front() -eq 'Model server') { return $true }; Start-Sleep -Milliseconds 100 }
    return $false
}
function Says() {
    $box = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::NameProperty), 'Model server'))
    if (!$box) { return '' }
    ($box.FindAll('Children', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }) -join ' | '
}
function Address([string]$to) { [In]::Chord([uint16[]]@(0x12, 0x41)); [In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Hands($to, 8); Enter }
function Until([scriptblock]$that, [int]$seconds = 10) { $end = (Get-Date).AddSeconds($seconds); while ((Get-Date) -lt $end) { if (& $that) { return $true }; Start-Sleep -Milliseconds 100 }; return $false }

# With no AI on the PC the first screen asks to sign in. A model server needs no sign-in.
Check ($null -ne (Hit 'settings' 'SetupAgent' 30)) 'a PC with no AI starts at the sign-in screen'
Check (Open-Box -Setup) 'the AI menu ends with a box for a model server of your own'
Shot 'ais-box'
Address 'http://models.example.com/v1'
Check (Until { (Says) -match 'private HTTP' }) 'an open address outside your network is turned down, and the box says why'
Address 'http://127.0.0.1:8098'
Check (Until { (Says) -match 'No model server answered' } 25) 'so is one where nothing answers'
Shot 'ais-box-nothing-there'
Mark
Address 'http://127.0.0.1:8099'
Check (Until { -not [In]::Shown('Model server') } 25) 'one that answers is taken, and the box closes'
Check (LogHas 'server Ready' 30) 'and it is listed with the other AIs'
$s = Saved
Check ($s.own_server -eq 'http://127.0.0.1:8099/v1' -and $s.provider -eq 'server' -and $s.model -eq 'house/model') "its first model that can use controls is in use ($($s.provider) $($s.model))"
Shot 'ais-in-use'

Press 'settings' 'Back' | Out-Null
Composer; [In]::Type('What is 17 plus 24?'); Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 30) 'a question is answered'
Check (Until { (Pill).words -eq '41' }) "a reply in the wrong form is asked for again, and only the good one shows ($((Pill).words))"
Shot 'ais-answer' 0
Composer; [In]::Type('Write Hello from a local model in Notepad'); Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: verified' 60) 'a job on the PC is finished, and Flick looked that it worked'
Check ((Notepad-Text) -match 'Hello from a local model') 'and the words are in Notepad'
Shot 'ais-job' 0
Kill-Notepad
$sent = Get-Content $asked -Raw
Check ($sent -notmatch 'words-only"') 'the model that only makes embeddings is never asked'

# Another AI in use doesn't lose the address, and forgetting it does.
Check (Open-Box) 'the box opens again'
Check ((Says) -match 'Forget this server') 'and can forget the server'
Shot 'ais-box-again'
[In]::Chord([uint16[]]@(0x12, 0x46))
Check (Until { -not [In]::Shown('Model server') }) 'forgetting closes the box'
$s = Saved
Check ($s.own_server -eq '' -and $s.server_url -eq '' -and $s.provider -eq '') 'nothing of it is left in the settings, and Flick is back on its own choice'
Check ($flick -and -not $flick.HasExited) 'Flick is still running'
Stop-Process -Id $server.Id -ErrorAction SilentlyContinue
Finish

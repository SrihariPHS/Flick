# A person goes on writing while Flick works, and starts at every moment of its task and not at one that suits it.
# The app Flick works in is fresh each time and stops answering for a while, as real ones do.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Install-Flick
$heard = Join-Path $env:TEMP 'flick-controls.json'
$words = 'dear all, the meeting moved to three. bring the new plans, please. thanks!'
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
function Fresh-Panel() {
    if ($script:panel) { Stop-Process -Id $script:panel.Id -Force -ErrorAction SilentlyContinue }
    for ($i = 0; $i -lt 40 -and [In]::Shown('Flick Controls'); $i++) { Start-Sleep -Milliseconds 100 }
    Set-Content -Path $heard -Value '{}'
    $script:panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'controls.ps1'), '-Log', $heard, '-Busy' -PassThru
    for ($i = 0; $i -lt 200 -and -not [In]::Shown('Flick Controls'); $i++) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds 400
}
function My-Notepad([string]$name) {
    Kill-Notepad
    $note = Join-Path $env:TEMP "flick-$name.txt"; Set-Content $note '' -NoNewline; Start-Process notepad $note
    for ($i = 0; $i -lt 60 -and [In]::Front() -notmatch $name; $i++) { Start-Sleep -Milliseconds 100 }
    return [In]::GetForegroundWindow()
}
function Letters([string]$what, $mine) {
    [In]::Pick($mine); Start-Sleep -Milliseconds 400
    $text = (Notepad-Text).Trim()
    if ($text -cne $words) { $results.Add("INFO it reads: $text"); Shot "lost-$($what -replace '\W+', '-')" 0 }
    Check ($text -ceq $words) "every letter lands in the person's window ($what)"
}
foreach ($at in 300, 700, 1100, 1500, 1900, 2300, 2700, 3100, 3500, 4000, 4600, 5300, 6200, 7200) {
    Fresh-Panel; $mine = My-Notepad "at-$at"
    Composer; [In]::Type('takeover fixture'); Mark; [In]::Follow(); [In]::Chord([uint16[]]@(0x0D))
    Start-Sleep -Milliseconds $at
    [In]::Pick($mine); [In]::Hands($words, 45)
    $ended = LogHas 'task finished' 40
    $front = [In]::Followed(); $got = Get-Content $heard -Raw | ConvertFrom-Json
    Letters "from $at ms" $mine
    $good = $ended -and $got.size -eq 'Extra Large' -and $got.agree -eq $true -and $got.volume -eq 40 -and $got.opened -eq 'beta.txt'
    if (-not $good) { $results.Add("INFO the app got $($got | ConvertTo-Json -Compress), Flick said '$((Pill).words)', the front: $front") }
    Check $good "and Flick finishes its own work (from $at ms)"
}
# Each tool that takes the front, with rests in the writing long enough for it to do so.
foreach ($round in 1..3) {
    Fresh-Panel; $mine = My-Notepad "rests-$round"
    Composer; [In]::Type('borrowing fixture'); Mark; [In]::Follow(); [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
    [In]::Pick($mine)
    foreach ($part in $words -split '(?<= )') { [In]::Hands($part, 45); Start-Sleep -Milliseconds (650 + 130 * $round) }
    $ended = LogHas 'task finished' 40; $results.Add("INFO the front: $([In]::Followed())"); $got = Get-Content $heard -Raw | ConvertFrom-Json
    Letters "with rests, $round" $mine
    Check ($ended -and $got.opened -eq 'beta.txt' -and $got.volume -eq 40) "and Flick finishes its own work (with rests, $round)"
    Get-Process | Where-Object Name -match '^(calc|win32calc|CalculatorApp)$' | Stop-Process -Force -ErrorAction SilentlyContinue
}
# They write to Flick itself meanwhile. What it does in the app never ends up in their draft, nor their draft in the app.
Fresh-Panel; Kill-Notepad
Composer; [In]::Type('takeover fixture'); Mark; [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 1000
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 400
[In]::Hands($words, 60)
$ended = LogHas 'task finished' 40; $got = Get-Content $heard -Raw | ConvertFrom-Json
Focus-Composer | Out-Null; $draft = Notepad-Text
Check ($draft.Trim() -ceq $words) "a draft in the pill stays whole: '$($draft.Trim())'"
Check ($ended -and $got.opened -eq 'beta.txt') 'and Flick finishes its own work behind it'
Finish

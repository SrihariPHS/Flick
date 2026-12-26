# Flick's own abilities on Windows, tried for real with a scripted model: tidying files and Undo, reading a photo of a letter, a private
# detail that no model may see, showing how step by step, and learning by watching. The files and details are made up and in a folder of their own.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }

Check ((Run-Exe $Exe @('--quiet') @{ FLICK_NO_LAUNCH = '1' }) -eq 0) 'installer exits cleanly'
Remove-ItemProperty $runKey -Name Flick -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $true
$person = Join-Path $env:TEMP 'flick made-up person'
Remove-Item $person -Recurse -Force -ErrorAction SilentlyContinue
$pile = Join-Path $person 'Documents\Pile'
New-Item -ItemType Directory -Force -Path $pile | Out-Null
foreach ($f in 'beach.jpg', 'garden.jpg', 'rates notice.pdf', 'song.mp3', 'recipe.txt') { "made up: $f" | Set-Content (Join-Path $pile $f) }
$before = (Get-ChildItem $pile -File | Sort-Object Name | ForEach-Object Name) -join ','
$bmp = New-Object System.Drawing.Bitmap 1400, 700
$g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::White); $g.TextRenderingHint = 'AntiAlias'
$g.DrawString("Dear Rosa Quill,`nYour library card runs out on`n14 March 2027.`nPlease bring it to the front desk.", (New-Object System.Drawing.Font 'Segoe UI', 44), [System.Drawing.Brushes]::Black, 60, 60)
$bmp.Save((Join-Path $person 'Documents\letter.png'), [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()

$heard = Join-Path $env:TEMP 'flick-form.json'
Remove-Item $heard, (Join-Path $env:TEMP 'flick-private.log'), (Join-Path $env:TEMP 'flick-guide.log'), (Join-Path $env:TEMP 'flick-shown.log') -ErrorAction SilentlyContinue
function Got([string]$name) { try { (Get-Content $heard -Raw | ConvertFrom-Json).$name } catch { $null } }
function Until([scriptblock]$so, [int]$seconds = 15) { $end = (Get-Date).AddSeconds($seconds); while ((Get-Date) -lt $end) { if (& $so) { return $true }; Start-Sleep -Milliseconds 200 }; return $false }
function Ask([string]$words) { Composer; [In]::Type($words); Mark; [In]::Chord([uint16[]]@(0x0D)) }
# Their yes, for as long as something still asks for one.
function Finish([int]$seconds = 40) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        if ((Fresh) -match 'task finished') { return $true }
        if (Hit 'pill' 'Allow' 1) { Press 'pill' 'Allow' | Out-Null; $script:asked++ }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1'; FLICK_HOME_FOLDER = $person; FLICK_THEME = 'dark' }
$flick = Start-Flick $base

# ------------------------------------------------------------------ files, and taking it back
Ask 'tidy fixture'
Check (Finish 150) 'a folder can be tidied, with the tools fetched on first use'
if ((Pill).words) { $results.Add("INFO tidied: $((Pill).words)") }
$after = @(Get-ChildItem $pile -Recurse -File)
Check ($after.Count -eq 5 -and @(Get-ChildItem $pile -File).Count -eq 0) "all five files are kept, sorted into folders ($(@(Get-ChildItem $pile -Directory | ForEach-Object Name) -join ', '))"
Check ([string](Pill).undo -ne '') 'Undo is offered'
Shot '40-tidied'
Check (Press 'pill' 'UndoIt') 'and can be pressed'
Check (Until { ((Get-ChildItem $pile -File | Sort-Object Name | ForEach-Object Name) -join ',') -eq $before } 20) 'everything is back where it was'
Start-Sleep -Milliseconds 700
Check ([string](Pill).undo -eq '') 'and is not offered twice'
Shot '41-undone'

# ------------------------------------------------------------------ a photo of a letter
Ask 'paper fixture'
Check (Finish 60) 'a photo of a letter can be read'
$words = [string](Pill).words
if ($words -notmatch '14 March 2027') { $results.Add("INFO the letter: $words") }
Check ($words -match '14 March 2027' -and $words -match 'Rosa Quill') 'and says what is written in it'

# ------------------------------------------------------------------ a private detail
$panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'form.ps1'), '-Log', $heard -PassThru
Check (Until { [In]::Shown('Flick Form') } 60) 'the form opens'
Ask 'private fixture'
Check (Until { [string](Pill).card -match 'phone' } 30) "a private card asks for it ($((Pill).card))"
Shot '42-private-card'
Focus-Composer | Out-Null
[In]::Type('0412 555 019'); [In]::Chord([uint16[]]@(0x0D))
Check (Until { [string](Pill).card -match 'postcode' } 5) 'then for the next one'
[In]::Chord([uint16[]]@(0x0D))
Check (Until { -not (Pill).card } 5) 'which can be skipped'
Check (Finish 60) 'and it carries on'
Check ((Got 'phone') -eq '0412 555 019') "the form got the real number ($(Got 'phone'))"
$private = Get-Content (Join-Path $env:TEMP 'flick-private.log') -Raw -ErrorAction SilentlyContinue
if ($private -notmatch 'leaks=0 named=True|leaks=0 named=true') { $results.Add("INFO private: $private") }
Check ($private -match 'leaks=0 named=true') 'and no model ever saw it'
$kept = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Flick') -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -lt 20MB } | Where-Object { try { [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($_.FullName)).Contains('0412 555 019') } catch { $false } }
Check (@($kept).Count -eq 0) "it is written down nowhere in the clear ($(@($kept | ForEach-Object Name) -join ', '))"
Shot '43-private-done'

# ------------------------------------------------------------------ a step at a time
Ask 'guide fixture'
if (Hit 'pill' 'Allow' 3) { Press 'pill' 'Allow' | Out-Null }
$one = Hit 'guide' 'Step' 20
Check ($one -and $one.text -eq 'Click Next' -and $one.step -eq 1) "the first step is outlined ($($one.text))"
Shot '44-guide-one'
[In]::Shift('Flick Form', 90, 50); Start-Sleep -Milliseconds 1200
$moved = Hit 'guide' 'Step' 2
Check ($one -and $moved -and [Math]::Abs($moved.x - $one.x - 90) -lt 6 -and [Math]::Abs($moved.y - $one.y - 50) -lt 6) 'and stays on its button when the window moves'
if ($moved) { [In]::Click($moved.x, $moved.y) }
Check (Until { (Got 'next') -eq 1 } 5) 'their click reaches the button under the outline'
Check (Until { (Hit 'guide' 'Step' 1).text -eq 'Click Finish' } 10) 'then the next step is shown'
Shot '45-guide-two'
$two = Hit 'guide' 'Step' 2
if ($two) { [In]::Click($two.x, $two.y) }
Check (LogHas 'task finished' 20) 'after the last one it says so'
Check ((Got 'finish') -eq 1) 'their last click counted once'
Check (@((Pill).guide | Where-Object { $_ }).Count -eq 0) 'and nothing is left on the screen'
Shot '46-guide-over'

# ------------------------------------------------------------------ learning by watching
Ask 'show you fixture'
Check (Until { (Pill).learning } 20) 'it watches when they offer to show it'
Shot '47-watching'
Start-Sleep -Milliseconds 700
if ($moved) { [In]::Click($moved.x, $moved.y) }
Start-Sleep -Milliseconds 900
if ($two) { [In]::Click($two.x, $two.y) }
Start-Sleep -Milliseconds 900
Mark
Check (Press 'pill' 'Shown') 'Done can be pressed'
Check (Finish 30) 'and it is learned'
$shown = Get-Content (Join-Path $env:TEMP 'flick-shown.log') -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
Check ($shown -match 'Next' -and $shown -match 'Finish') 'it saw both presses, by name'
if ($shown -notmatch 'Finish') { $results.Add("INFO shown: $shown") }
Shot '48-learned'
Check (-not (Pill).learning) 'and has stopped watching'
Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Remove-Item $person -Recurse -Force -ErrorAction SilentlyContinue
$tools = Join-Path $local 'tools'
Check (Test-Path $tools) 'the tools it fetched are in a folder of their own'
Check ((Run-Exe $installed @('--uninstall', '--quiet')) -eq 0 -and (Wait-Gone $tools 10)) 'and go when Flick is uninstalled'

$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

# From the public beta to this version with the install line, and back again. The beta is the real one people have.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
$arch = if ($Exe.EndsWith('arm64.exe')) { 'arm64' } else { 'x64' }
$mine = (Get-FileHash $Exe -Algorithm SHA256).Hash.ToLower()
$site = Join-Path $env:TEMP 'flick-site'
New-Item -ItemType Directory -Force -Path (Join-Path $site 'v1') | Out-Null
Copy-Item $Exe (Join-Path $site "v1\Flick-Windows-$arch.exe")
"windows-$arch 1.0.0 v1 $mine Flick-Windows-$arch.exe" | Set-Content (Join-Path $site 'latest.txt')

$beta = Join-Path $env:TEMP 'beta7.exe'
Invoke-WebRequest 'https://github.com/SrihariPHS/Flick/releases/download/windows-native-7/Flick-Windows-x64.exe' -OutFile $beta
$old = '44ae3d173c2bfcefa8042faf9abf1590aeafde49f69887e56e3e490a1eec7b23'
Check ((Get-FileHash $beta).Hash.ToLower() -eq $old) 'this is the beta people have'
Check ((Run-Exe $beta @('--quiet') @{ FLICK_NO_LAUNCH = '1' }) -eq 0) 'the beta installs'
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1'; FLICK_THEME = 'dark' }

# What somebody has after using it for a while.
$flick = Start-Flick $base
Start-Sleep -Seconds 2
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force
Set-Setting 'welcomed' $true
Set-Setting 'auto_access' $false
Set-Setting 'effort' 3
Set-Setting 'model' 'gpt-6-luna'
Set-Setting 'memories' @('Call me Rosa', 'The garden photos are in Pictures\Garden')
Set-Setting 'approved' @('app|notepad.exe', 'app|calculatorapp.exe')
$flick = Start-Flick $base
Check ($null -ne (Pill)) 'and runs with their settings'
Composer; [In]::Type('What can you do?'); Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 30) 'and answers'
Shot '50-beta'
# The order of names is no matter, only what they are set to.
function Kept() { $j = Get-Content $settingsFile -Raw | ConvertFrom-Json; "$($j.welcomed) $($j.auto_access) $($j.effort) $($j.model) $($j.memories -join ';') $($j.approved -join ';')" }
$had = Kept
$results.Add("INFO settings: $had")

# The python on every runner serves this version the way GitHub will.
$server = Start-Process python -ArgumentList '-m', 'http.server', '8018', '--bind', '127.0.0.1', '--directory', $site -PassThru -WindowStyle Hidden
Start-Sleep -Seconds 2
$env:FLICK_LATEST = 'http://127.0.0.1:8018/latest.txt'; $env:FLICK_DOWNLOADS = 'http://127.0.0.1:8018'
function Line([string]$with) { powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -Raw '$PSScriptRoot\..\Install.ps1'))) -NoLaunch $with" 2>&1 | Out-String }
function Now() { (Get-FileHash $installed -Algorithm SHA256).Hash.ToLower() }

$said = Line ''
Check ((Now) -eq $mine) 'the install line puts this version in its place, with the beta still open'
if ((Now) -ne $mine) { $results.Add("INFO $said") }
# Its helper leaves by itself just after it, which a busy PC can take a moment over.
for ($i = 0; $i -lt 15 -and (Get-Process Flick -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
foreach ($f in Get-CimInstance Win32_Process -Filter "Name = 'Flick.exe'") { $results.Add("INFO still running: $($f.ProcessId) from $($f.ParentProcessId): $($f.CommandLine)") }
Check (@(Get-Process Flick -ErrorAction SilentlyContinue).Count -eq 0) 'the beta was closed for it'
Check ((Kept) -eq $had) 'their settings, notes and approvals are untouched'
$flick = Start-Flick $base
Composer; [In]::Type('What can you do?'); Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 30) 'and this version answers with them'
Check ((Kept) -eq $had) 'and has not changed any of them'
$results.Add("INFO settings: $(Kept)")
Check ((Hit 'settings' 'SetupAgent' 1) -eq $null) 'nobody is taken through setup again'
Shot '51-upgraded'

$said = Line '-Previous'
Check ((Now) -eq $old) 'the way back puts the beta back'
if ((Now) -ne $old) { $results.Add("INFO $said") }
$flick = Start-Flick $base
Composer; [In]::Type('What can you do?'); Mark; [In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 30) 'which works'
Check ((Kept) -eq $had) 'with their settings as they were'
Shot '52-back'
$said = Line ''
Check ((Now) -eq $mine) 'and the install line goes forward again'
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue

$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

# A new PC: installing, a failed install, updating, the first setup with the real download, and removing it.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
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
Check ((RunValue) -match [regex]::Escape($installed) -and (RunValue) -match '--startup') 'starts quietly at sign-in from the installed copy'
$version = (& $installed --version | Out-String).Trim()
Check ($version -match '^Flick \d+\.\d+\.\d+$') "the installed copy runs ($version)"
$desktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Flick.lnk'
Check (Test-Path $desktopLink) 'adds Flick to the desktop'

# An automatic sign-in launch must preserve a deliberately hidden pill, while a
# click on the installed executable must still make Flick visible. This covers
# the cold-launch case where the last session ended after the user pressed Esc.
Set-Setting 'welcomed' $true
Set-Setting 'pill_open' $false
$launchTest = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$flick = Start-Flick $launchTest @('--startup')
Start-Sleep -Seconds 1
Check (-not (Pill).visible) 'sign-in startup leaves a hidden pill hidden'
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$flick = Start-Flick $launchTest
Check ((Pill).visible -and (Pill).typing) 'a deliberate launch opens a hidden pill'
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$raw = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($installed))
Check (-not ($raw -match 'VCRUNTIME140|MSVCP140|api-ms-win-crt')) 'runs on a PC without the Visual C++ runtime'
$sizeMB = [math]::Round((Get-Item $installed).Length / 1MB, 2)
$results.Add("INFO exe size $sizeMB MB")

# Test the release script unchanged, substituting only the HTTP transport.
if ($Exe.EndsWith('x64.exe')) {
    & {
        $candidate = $Exe
        $fixtureHash = Join-Path $Out 'fixture.sha256'
        ('0' * 64 + '  Flick-Windows-x64.exe') | Set-Content -LiteralPath $fixtureHash
        $stamp = (Get-Item $installed).LastWriteTimeUtc
        function Invoke-WebRequest([string]$Uri, [switch]$UseBasicParsing, [string]$OutFile) {
            if ($Uri.EndsWith('.sha256')) {
                Copy-Item -LiteralPath $fixtureHash -Destination $OutFile
                Write-Host "Supplied checksum: $(Get-Content -LiteralPath $OutFile)"
            } elseif ($Uri.EndsWith('Flick-Windows-x64.exe')) { Copy-Item $candidate $OutFile }
            else { throw "Unexpected installer URL $Uri" }
        }
        $rejected = $false
        try { & "$PSScriptRoot/../Install.ps1" -NoLaunch } catch { Write-Host $_.Exception.Message; $rejected = $_.Exception.Message -like '*could not be verified*' }
        Check $rejected 'script rejects a mismatched SHA-256 before launch'
        Check ($stamp -eq (Get-Item $installed).LastWriteTimeUtc) 'bad checksum leaves the installed file untouched'
        Copy-Item "$candidate.sha256" $fixtureHash -Force
        & "$PSScriptRoot/../Install.ps1" -NoLaunch
        Check ((Get-FileHash $installed).Hash -eq (Get-FileHash $Exe).Hash) 'script updates and verifies the installed app'
        # As people paste it, in the PowerShell that comes with Windows.
        Add-Content -Path $installed -Value 'FLICK-CI-PASTED' -Encoding Ascii
        $paste = Join-Path $Out 'paste.ps1'
        @"
function Invoke-WebRequest([string]`$Uri, [switch]`$UseBasicParsing, [string]`$OutFile) {
    if (`$Uri.EndsWith('.sha256')) { Copy-Item -LiteralPath '$candidate.sha256' -Destination `$OutFile } else { Copy-Item '$candidate' `$OutFile }
}
`$env:FLICK_NO_LAUNCH = '1'
Get-Content -Raw '$PSScriptRoot/../Install.ps1' | iex
"@ | Set-Content $paste
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $paste | Out-Host
        Check ((Get-FileHash $installed).Hash -eq (Get-FileHash $Exe).Hash) 'the pasted line installs it in Windows PowerShell'
    }
}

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

# ------------------------------------------------------------------ a new PC, for real
# No stand-in here: the real download, the real assistant and the real sign-in page. Only the signing in is left out.
function Stage([string]$want, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if ((Pill).stage -match $want) { return $true }; Start-Sleep -Milliseconds 200 }
    Write-Host "stage is $((Pill).stage)"; return $false
}
$env:CODEX_HOME = Join-Path $env:TEMP 'flick-new-pc'
New-Item -ItemType Directory -Force $env:CODEX_HOME | Out-Null
$flick = Start-Flick @{ FLICK_TEST_HITS = '1'; FLICK_THEME = 'light'; FLICK_TEST_OFFLINE = '1' }
Check (Stage '^Trouble' 20) 'with no internet, setup says so'
Shot '00a-offline-light'
$began = Get-Date
Check (Press 'settings' 'SetupAgent') 'try again can be pressed'
Start-Sleep -Milliseconds 1200
Shot '00b-getting-light' 0
Check (Stage '^SignIn' 300) 'Flick fetches what it needs by itself and starts it'
$results.Add("INFO ready to sign in after $([math]::Round(((Get-Date) - $began).TotalSeconds)) s")
Shot '00c-sign-in-light'
Mark
Check (Press 'settings' 'SetupAgent') 'the sign-in button can be pressed'
Check (LogHas 'opening the sign-in page' 20) 'the real sign-in page is asked for and opened'
Check (Stage '^Waiting' 5) 'setup waits for the browser'
Start-Sleep -Seconds 4
Shot '00d-browser'
Get-Process msedge, firefox, chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
Shot '00e-waiting-light'
$held = @(Get-ChildItem (Join-Path $local 'codex') | ForEach-Object Name)
$results.Add("INFO helper folder: $($held -join ', ')")
Check ($held.Count -eq 1 -and $held[0] -like 'codex-app-server-*.exe') 'only the helper is kept'
Remove-Item Env:CODEX_HOME

# The same steps with a stand-in that does sign in, through to a first request.
foreach ($look in 'dark', 'light') {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Set-Setting 'welcomed' $false
    $flick = Start-Flick @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1'; FLICK_THEME = $look; FLICK_FAKE_SIGNED_OUT = '1' }
    Check (Stage '^SignIn' 10) "a new user is asked to sign in ($look)"
    Start-Sleep -Milliseconds 1500
    Shot "00f-sign-in-$look"
    Start-Sleep -Milliseconds 3500
    Shot "00g-demo-$look" 0
    Check (Press 'settings' 'SetupAgent') "sign in ($look)"
    Check (Stage '^Waiting' 5) "waiting for the browser ($look)"
    Shot "00h-waiting-$look"
    Check (Stage '^Ready' 10) "signing in finishes setup by itself ($look)"
    Shot "00i-ready-$look"
    Mark
    Check (Press 'settings' 'Try(0)') "an example can be picked ($look)"
    Check (LogHas 'task finished: verified' 40) "the example starts at once and is done ($look)"
    Shot "00j-first-request-$look"
    Kill-Notepad
}
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $true
$flick = Start-Flick $base

# ------------------------------------------------------------------ uninstall
# Flick is left running: the uninstaller has to close it itself.
if (Test-Path $log) { Copy-Item $log (Join-Path $Out 'flick.log') }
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
Finish

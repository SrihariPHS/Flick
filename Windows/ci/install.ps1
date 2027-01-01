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
Check ((Pill).visible -and (Pill).typing -and [In]::Front() -eq 'Flick pill') 'a deliberate launch opens a hidden pill with the keyboard'
$script:drop = $true
$flick = Start-Flick $launchTest @('--startup')
Check ((Pill).visible -and (Pill).width -le 60 -and [In]::Front() -ne 'Flick pill') 'a restart restores the drop without taking the keyboard'
Shot '00-restored'
$script:drop = $false
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$raw = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($installed))
Check (-not ($raw -match 'VCRUNTIME140|MSVCP140|api-ms-win-crt')) 'runs on a PC without the Visual C++ runtime'
$sizeMB = [math]::Round((Get-Item $installed).Length / 1MB, 2)
$results.Add("INFO exe size $sizeMB MB")

$version = [regex]::Match((Get-Content -Raw "$PSScriptRoot/../Cargo.toml"), '(?m)^version = "([\d.]+)"').Groups[1].Value
# Test the release script unchanged, substituting only the HTTP transport.
if ($Exe.EndsWith('x64.exe')) {
    & {
        $candidate = $Exe
        $fixture = Join-Path $Out 'fixture-latest.txt'
        $listing = "windows-x64 $version windows-native-13 {0} Flick-Windows-x64.exe"
        ($listing -f ('0' * 64)) | Set-Content -LiteralPath $fixture
        $stamp = (Get-Item $installed).LastWriteTimeUtc
        $transport = @{ downloads = 0 }
        function Invoke-WebRequest([string]$Uri, [switch]$UseBasicParsing, [string]$OutFile, [int]$TimeoutSec) {
            if ($Uri.EndsWith('latest.txt')) { Copy-Item -LiteralPath $fixture -Destination $OutFile }
            elseif ($Uri.EndsWith('Flick-Windows-x64.exe')) {
                $transport.downloads++
                if ($transport.downloads -eq 1) { 'partial' | Set-Content $OutFile; throw 'interrupted' }
                Copy-Item $candidate $OutFile
            } else { throw "Unexpected installer URL $Uri" }
        }
        # It says so and ends with a code, or throws: both are a refusal, as long as it names the download.
        $global:LASTEXITCODE = 0
        $said = try { & "$PSScriptRoot/../Install.ps1" -NoLaunch 6>&1 | Out-String } catch { $global:LASTEXITCODE = 1; $_.Exception.Message }
        Write-Host $said
        $rejected = $LASTEXITCODE -ne 0 -and $said -match "could not be verified|didn't arrive in one piece"
        Check $rejected 'script rejects a mismatched SHA-256 before launch'
        Check ($stamp -eq (Get-Item $installed).LastWriteTimeUtc) 'bad checksum leaves the installed file untouched'
        Check ($transport.downloads -eq 2) 'an interrupted transfer is retried from a clean file'
        ($listing -f (Get-FileHash $candidate).Hash) | Set-Content -LiteralPath $fixture
        & "$PSScriptRoot/../Install.ps1" -NoLaunch
        Check ($transport.downloads -eq 2) 'an already current installation needs no executable download'
        Add-Content -Path $installed -Value 'FLICK-CI-OLDER' -Encoding Ascii
        & "$PSScriptRoot/../Install.ps1" -NoLaunch
        Check ((Get-FileHash $installed).Hash -eq (Get-FileHash $Exe).Hash) 'script updates and verifies the installed app'
        # As people paste it, in the PowerShell that comes with Windows.
        Add-Content -Path $installed -Value 'FLICK-CI-PASTED' -Encoding Ascii
        $paste = Join-Path $Out 'paste.ps1'
        @"
function Invoke-WebRequest([string]`$Uri, [switch]`$UseBasicParsing, [string]`$OutFile, [int]`$TimeoutSec) {
    if (`$Uri.EndsWith('latest.txt')) { Copy-Item -LiteralPath '$fixture' -Destination `$OutFile } else { Copy-Item '$candidate' `$OutFile }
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
# Windows can still be looking through a program that has just run.
for ($i = 0; $i -lt 60; $i++) { try { Add-Content -Path $installed -Value 'FLICK-CI-OLD-COPY' -Encoding Ascii -ErrorAction Stop; break } catch { Start-Sleep -Milliseconds 500 } }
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
# A closed or corrupted download must never replace the installed program.
$pending = Join-Path $installDir 'Flick.pending.exe'
$marker = Join-Path $installDir 'Flick.pending.sha256'
$beforeUpdate = (Get-FileHash $installed).Hash
'partial' | Set-Content -LiteralPath $pending
"$version $beforeUpdate" | Set-Content -LiteralPath $marker -NoNewline
$flick = Start-Flick $base
Check ((Pill).visible -and -not (Test-Path $marker) -and (Get-FileHash $installed).Hash -eq $beforeUpdate) 'a corrupt update is discarded before launch'
Composer
Mark
[In]::Type('slowly count')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 1000
$code = Run-Exe $Exe @('--quiet') $quietNoLaunch
Check ($code -eq 5 -and -not $flick.HasExited -and (Test-Path $marker)) 'a busy update waits for a restart'
Check ((Get-FileHash $pending).Hash -eq $beforeUpdate) 'the waiting update is intact'
Check (LogHas 'task finished: answer' 35) 'the original request finishes uninterrupted'
Stop-Process -Id $flick.Id -Force
Start-Sleep -Milliseconds 500
Add-Content -Path $installed -Value 'FLICK-CI-BEFORE-RESTART' -Encoding Ascii
Set-Setting 'esc_stops' $true
$flick = Start-Flick $base @('--settings')
Check ($null -ne (Hit 'settings' 'Option(416)' 20)) 'restart preserves the Settings task'
Check ((Get-FileHash $installed).Hash -eq $beforeUpdate -and -not (Test-Path $marker)) 'restart applies the waiting program exactly once'
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).esc_stops) 'the update keeps opt-in settings'
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'esc_stops' $false
Set-Setting 'welcomed' $false

# No stand-in here: the real download, the real assistant and the real sign-in page. Only the signing in is left out.
function Stage([string]$want, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if ((Pill).stage -match $want) { return $true }; Start-Sleep -Milliseconds 200 }
    Write-Host "stage is $((Pill).stage)"; return $false
}
$env:CODEX_HOME = Join-Path $env:TEMP 'flick-new-pc'
New-Item -ItemType Directory -Force $env:CODEX_HOME | Out-Null
# An earlier start on a slow PC may have fetched the helper already. A new PC has none.
Remove-Item (Join-Path $env:LOCALAPPDATA 'Flick\codex') -Recurse -Force -ErrorAction SilentlyContinue
$flick = Start-Flick @{ FLICK_TEST_HITS = '1'; FLICK_THEME = 'light'; FLICK_TEST_OFFLINE = '1' }
Check (Stage '^Trouble' 60) 'with no internet, setup says so'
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
Check (Press 'settings' 'Option(419)') 'an abandoned browser challenge can be discarded'
Check (Stage '^SignIn' 20) 'starting over offers a fresh sign-in'
Check ($null -ne (Hit 'settings' 'Model' 3)) 'the AI picker stays reachable while signed out'
$held = @(Get-ChildItem (Join-Path $local 'codex') | ForEach-Object Name)
$results.Add("INFO helper folder: $($held -join ', ')")
Check ($held.Count -eq 2 -and @($held -like 'codex-app-server-*.exe').Count -eq 1 -and $held -contains 'codex-code-mode-host.exe') 'both of Codex''s programs are there, and nothing else'
# A PC that was set up before the second one was known to be needed: without it the AI can talk but do nothing.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 1
Remove-Item (Join-Path $local 'codex/codex-code-mode-host.exe')
$flick = Start-Flick @{ FLICK_TEST_HITS = '1'; FLICK_THEME = 'light' }
Check ((Stage '^SignIn' 120) -and (Test-Path (Join-Path $local 'codex/codex-code-mode-host.exe'))) 'the one that is missing is fetched by itself'
# Truncation leaves a file in place. Setup must still repair both programs.
Stop-Process -Id $flick.Id -Force; $null = $flick.WaitForExit(5000)
$parts = @(Get-FileHash "$local/codex/*.exe")
foreach ($file in $parts) {
    Check (Soon { try { [IO.File]::WriteAllBytes($file.Path, [byte[]]@()); return $true } catch { return $false } }) 'a helper was truncated in place'
}
$flick = Start-Flick @{ FLICK_TEST_HITS = '1' }
Check ((Stage '^SignIn' 300) -and $parts.Count -eq 2 -and @($parts | Where-Object { (Get-FileHash $_.Path).Hash -ne $_.Hash }).Count -eq 0) 'setup repaired the truncated app server and host before sign-in'
Remove-Item Env:CODEX_HOME

# A virus scanner looks a new program over before it runs, for minutes on a slow PC. Flick says so and is not stuck.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $false
$flick = Start-Flick @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1'; FLICK_THEME = 'light'; FLICK_FAKE_SIGNED_OUT = '1'; FLICK_TEST_SCAN = '36000' }
Check (Stage '^Starting' 8) 'while Windows checks Codex, setup says so'
Shot '00f-starting-light' 0
Check ((Get-Process -Id $flick.Id).Responding -and $null -ne (Hit 'settings' 'Model' 3)) 'and Flick still answers'
Start-Sleep -Seconds 20
Check ((Pill).stage -match '^Starting') 'it is given the time it needs'
Check (Stage '^SignIn' 25) 'and setup goes on by itself once it runs'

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
    [In]::Chord([uint16[]]@(0x09))
    Check (Soon { (Pill).focus -eq 'SetupDone' }) "the first Tab opens Flick without starting an example ($look)"
    Shot "00i-ready-$look"
    Mark
    Check (Press 'settings' 'Try(0)') "an example can be picked ($look)"
    Check (LogHas 'task finished: verified' 40) "the example starts at once and is done ($look)"
    Shot "00j-first-request-$look"
    Kill-Notepad
}
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $true
Set-Setting 'memories' @(('A long note with punctuation, line breaks and Unicode. ' * 12), 'A second note stays readable.')
foreach ($case in @(@('light', 96), @('dark', 144), @('contrast', 192))) {
    $look = $case[0]
    $dpi = $case[1]
    $flick = Start-Flick ($base + @{ FLICK_THEME = $look; FLICK_TEST_PANEL_DPI = "$dpi"; FLICK_REDUCED_MOTION = '1' })
    # Settings comes up under a pointer that lies still. That may not take the keys' place.
    [In]::Move(512, 380)
    Check ((Run-Exe $installed @('--settings')) -eq 0) "the taskbar Settings command reaches the running copy ($look)"
    Check ($null -ne (Hit 'settings' 'Page(1)' 8)) "Settings opens ($look)"
    $settingsFront = $false
    $frontEnd = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $frontEnd) {
        if ([In]::Front() -eq 'Flick settings') { $settingsFront = $true; break }
        Start-Sleep -Milliseconds 100
    }
    Check $settingsFront "Settings takes focus before keyboard input ($look)"
    if ($settingsFront) {
        [In]::Chord([uint16[]]@(0x24))
        [In]::Chord([uint16[]]@(0x27))
        Start-Sleep -Milliseconds 300
    }
    Check ((Pill).focus -eq 'Page(1)') "Home and Right move focus ($look)"
    Shot "01-settings-$look-$dpi"
    [In]::Move(512, 300); Start-Sleep -Milliseconds 300
    Check (-not (Pill).focus) "a pointer that moves takes over from the keys ($look)"
    [In]::Chord([uint16[]]@(0x23))
    Check (Soon { (Pill).focus -eq 'Option(904)' }) "End reaches the last setting ($look)"
    $last = Hit 'settings' 'Option(904)' 2
    Check ($last -and $last.y -lt [In]::GetSystemMetrics(1)) "the last setting scrolls into view ($look)"
    Shot "01-end-$look-$dpi" 100
    [In]::Chord([uint16[]]@(0x20))
    Check (Stage '^Ready' 8) "End and Space reopen setup with the existing assistant ($look)"
    Shot "02-ready-$look-$dpi"
    Check (Press 'settings' 'SetupDone') "setup returns to Flick ($look)"
    $null = Run-Exe $installed @('--settings')
    foreach ($page in 2, 3, 4) {
        Check (Press 'settings' "Page($page)") "Settings page $page opens ($look)"
        Shot "03-page-$page-$look-$dpi"
    }
    Check (Press 'settings' 'Page(1)') 'back to General'
    $old = (Get-Content $settingsFile -Raw | ConvertFrom-Json).pill_top
    Check (Press 'settings' 'Option(912)') 'open the placement menu'
    Start-Sleep -Milliseconds 250
    [In]::Chord([uint16[]]@(0x1B))
    Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).pill_top -eq $old) 'closing the placement menu keeps the current setting'
    Check (Press 'settings' 'Back') 'close Settings'
}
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

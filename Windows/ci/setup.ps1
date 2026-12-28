# A new PC, from the line people paste to a first request, a later update and taking Flick away again.
# The line runs in the PowerShell every PC has (5.1) and in PowerShell 7. The assistant is Flick's stand-in, except
# where it says it is real. Nothing here signs in anywhere.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    # The commit whose latest.txt says what is published now.
    [Parameter(Mandatory = $true)][string]$Commit
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }

function Stage([string]$want, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if ((Pill).stage -match $want) { return $true }; Start-Sleep -Milliseconds 200 }
    Write-Host "stage is $((Pill).stage)"; return $false
}

# ------------------------------------------------------------------ the line itself
$arch = if ($Exe.EndsWith('arm64.exe')) { 'arm64' } else { 'x64' }
$name = "Flick-Windows-$arch.exe"
$sum = (Get-FileHash $Exe).Hash.ToLower()
$version = [regex]::Match((Get-Content "$PSScriptRoot/../Cargo.toml" -Raw), '(?m)^version = "([\d.]+)"').Groups[1].Value
$site = Join-Path $env:TEMP 'flick-site'
New-Item -ItemType Directory -Force -Path (Join-Path $site 'v1') | Out-Null
Copy-Item $Exe (Join-Path $site "v1/$name")
Copy-Item "$PSScriptRoot/../Install.ps1" $site
function List([string]$file, [string]$sum, [string]$release = 'v1') { "# a comment", "mac-arm64 1.0.0 v1 $('0' * 64) Flick-Mac-arm64.zip", "windows-$arch $version $release $sum $name" | Set-Content (Join-Path $site $file) }
List 'latest.txt' $sum
List 'damaged.txt' ('0' * 64)
List 'missing.txt' $sum 'v0'
$python = (Get-Command python).Source
$server = Start-Process -FilePath $python -ArgumentList "`"$PSScriptRoot/serve.py`"", 8765, "`"$site`"" -PassThru -WindowStyle Hidden
$here = 'http://127.0.0.1:8765'
for ($i = 0; $i -lt 50; $i++) { try { Invoke-WebRequest "$here/latest.txt" -UseBasicParsing | Out-Null; break } catch { Start-Sleep -Milliseconds 200 } }

# Pasted into a window of its own, as people do it. Gives what it said, and whether it worked.
function Line([string]$shell, [string]$list, [string]$downloads = $here, [bool]$open = $false) {
    # An empty one is the same as none.
    $env:FLICK_LATEST = $list; $env:FLICK_DOWNLOADS = $downloads; if (-not $open) { $env:FLICK_NO_LAUNCH = '1' }
    $said = & $shell -NoProfile -ExecutionPolicy Bypass -Command "irm $here/Install.ps1 | iex; if (`$LASTEXITCODE) { exit 1 }" 2>&1 | Out-String
    $ok = $LASTEXITCODE -eq 0
    Remove-Item Env:FLICK_LATEST, Env:FLICK_DOWNLOADS, Env:FLICK_NO_LAUNCH -ErrorAction SilentlyContinue
    Write-Host $said.Trim()
    [pscustomobject]@{ Said = $said; Ok = $ok }
}
function Have([string]$want) { (Test-Path $installed) -and (Get-FileHash $installed).Hash -eq $want }
foreach ($shell in 'powershell', 'pwsh') {
    $kind = "Windows PowerShell $(& $shell -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')"
    $results.Add("INFO $kind")
    $r = Line $shell 'http://127.0.0.1:9/latest.txt'
    Check (-not $r.Ok -and $r.Said -match 'internet connection' -and $r.Said -notmatch 'At line') "$shell, no internet: it says so in plain words"
    $r = Line $shell "$here/missing.txt"
    Check (-not $r.Ok -and $r.Said -match 'Try again in a little while') "$shell, a missing download: it says so"
    $r = Line $shell "$here/damaged.txt"
    Check (-not $r.Ok -and $r.Said -match 'Nothing was changed') "$shell, a damaged download is not used"
    Check (-not (Test-Path $installDir) -and $null -eq (RunValue)) "$shell, and none of those leave anything behind"
    # What is on GitHub today, fetched from there, and then this build over it.
    $r = Line $shell "https://raw.githubusercontent.com/SrihariPHS/Flick/$Commit/latest.txt" ''
    Check ($r.Ok -and (Test-Path $installed)) "$shell, the published Flick installs from GitHub"
    $results.Add("INFO published: $((& $installed --version | Out-String).Trim())")
    Set-Setting 'effort' 3
    $r = Line $shell "$here/latest.txt"
    Check ($r.Ok -and (Have $sum)) "$shell, the same line updates it"
    Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).effort -eq 3) "$shell, and the update keeps settings"
    $r = Line $shell "$here/latest.txt"
    Check ($r.Ok -and $r.Said -match 'newest') "$shell, again: it is already the newest"
    $before = (Get-Item $installed).LastWriteTimeUtc
    $r = Line $shell "$here/damaged.txt"
    Check (-not $r.Ok -and (Have $sum) -and (Get-Item $installed).LastWriteTimeUtc -eq $before) "$shell, a damaged update leaves the one you have"
    $code = Run-Exe $installed @('--uninstall', '--quiet')
    Check ($code -eq 0 -and (Wait-Gone $installDir 20)) "$shell, removed again"
    # The next one is a new person: no settings, nothing fetched.
    Remove-Item (Split-Path $settingsFile), $local -Recurse -Force -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------------ a new PC, for real
# Installed with the line and opened by it. The real download, the real assistant and the real sign-in page: only the
# signing in is left out.
$env:CODEX_HOME = Join-Path $env:TEMP 'flick-new-pc'
New-Item -ItemType Directory -Force $env:CODEX_HOME | Out-Null
$env:FLICK_TEST_HITS = '1'; $env:FLICK_THEME = 'light'; $env:FLICK_TEST_OFFLINE = '1'
$r = Line 'powershell' "$here/latest.txt" $here $true
Remove-Item Env:FLICK_TEST_HITS, Env:FLICK_THEME, Env:FLICK_TEST_OFFLINE
Check ($r.Ok -and $r.Said -match 'opening now') 'the line installs Flick and says it is opening'
$atSignIn = RunValue
Check ($atSignIn -match [regex]::Escape($installed)) 'and it will start at sign-in'
# Windows gets round to that list minutes after signing in, which on a fresh runner is in the middle of these checks.
Remove-ItemProperty $runKey -Name Flick
$desktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Flick.lnk'
Check ((Test-Path $desktopLink) -and (Test-Path $menuLink)) 'it is on the desktop and in the Start menu'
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


# ------------------------------------------------------------------ the whole way, with a stand-in that does sign in
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
# What a screen reader finds in Flick's window.
function Reader() {
    $mine = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ClassNameProperty), 'Flick.Settings'
    $w = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', $mine)
    if (-not $w) { return @() }
    return @($w.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition))
}
function Read-Button([string]$name) { Reader | Where-Object { $_.Current.Name -eq $name -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button } | Select-Object -First 1 }
function Invoke-Button([string]$name) {
    $b = Read-Button $name
    if (-not $b) { Write-Host "nothing called $name"; return $false }
    $b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke(); return $true
}
# A switch in Windows' Settings, pressed the way a person's tools press it. True once it has changed.
function Turn-On([string]$name, [string]$key) {
    $all = [Windows.Automation.AutomationElement]::RootElement
    $is = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::NameProperty), $name
    foreach ($e in $all.FindAll('Descendants', $is)) {
        $p = $null
        if (-not $e.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { continue }
        # The page is still filling in when it first shows, and can miss a press.
        for ($try = 0; $try -lt 3; $try++) {
            try { if ($p.Current.ToggleState -ne 'On') { $p.Toggle() } } catch { Write-Host "switch: $($_.Exception.Message)" }
            Start-Sleep -Milliseconds 700
            if ((Get-ItemProperty $key).Value -eq 'Allow') { return $true }
        }
    }
    return $false
}
# The bar is there once it is in front of Settings and has stopped moving.
function Bar([string]$want) {
    $began = Get-Date
    if (-not (Stage "^Switch\($want" 25)) { return $false }
    while (-not (Pill).bar) { if (((Get-Date) - $began).TotalSeconds -gt 25) { return $false }; Start-Sleep -Milliseconds 100 }
    $results.Add("INFO the bar was there after $([math]::Round(((Get-Date) - $began).TotalSeconds, 1)) s")
    return $true
}
$fake = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }

# Dark, by pointer. Two of the three microphone switches are off.
Set-Microphone Allow Deny Deny
Start-Sleep -Seconds 1
# Newer Windows 11 keeps its switches somewhere else, so there Flick is told to go by what is set here.
$says = powershell -NoProfile -Command '[Windows.Devices.Enumeration.DeviceAccessInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]::CreateFromDeviceClass(1).CurrentStatus'
$results.Add("INFO Windows says the microphone is: $says")
if ("$says" -eq 'Allowed') { $fake.FLICK_TEST_MICROPHONE = '1' }
Set-Setting 'welcomed' $false
$flick = Start-Flick ($fake + @{ FLICK_THEME = 'dark'; FLICK_FAKE_SIGNED_OUT = '1' })
Check (Stage '^SignIn' 10) 'a new person is asked to sign in'
Start-Sleep -Milliseconds 1500
Shot '01-sign-in-dark'
Check (Press 'settings' 'SetupAgent') 'sign in'
Check (Stage '^Waiting' 5) 'Flick waits for the browser'
Shot '02-waiting-dark'
Check (Stage '^Microphone\(Apps' 10) 'signed in, it sees the microphone is off'
Start-Sleep -Milliseconds 1700
Shot '03-microphone-dark' 0
# Flick is closed halfway, and carries on from here.
$flick = Start-Flick ($fake + @{ FLICK_THEME = 'dark' })
Check (Stage '^Microphone\(Apps' 10) 'closed halfway, it opens where it was'
Mark
Check (Press 'settings' 'SetupAgent') 'open the microphone settings'
Check (Bar 'Apps') 'a bar comes up beside Settings'
Shot '04-bar-moving-dark' 0
Shot '04-bar-dark' 1500
Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -Force
Check (Stage '^Microphone' 10) 'Settings closed halfway: the button is back'
Shot '05-settings-closed-dark'
Check (Press 'settings' 'SetupAgent') 'open them again'
Check (Bar 'Apps') 'and the bar is back'
Start-Sleep -Seconds 2
$real = Turn-On 'Let apps access your microphone' "HKCU:\$consent"
$results.Add("INFO pressed the real switch: $real")
if (-not $real) { Set-Microphone Allow Allow Deny }
Check (Stage '^Switch\(Desktop' 8) 'it notices, and names the next switch'
Shot '06-bar-next-dark'
$real = Turn-On 'Let desktop apps access your microphone' "HKCU:\$consent\NonPackaged"
$results.Add("INFO pressed the real switch: $real")
if (-not $real) { Set-Microphone Allow Allow Allow }
Check (Stage '^Ready' 8) 'it notices that too, and moves on by itself'
Start-Sleep -Seconds 1
Check ($null -eq (Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object MainWindowHandle) -or -not [In]::Shown('Settings')) 'the Settings window it opened is closed again'
Shot '07-ready-dark'
Mark
Check (Press 'settings' 'SetupDone') 'the person can open Flick to practise'
Check (Pill-Ready) 'the practice opens Flick'
Composer
[In]::Type('Open Notepad and type Hello from Flick')
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'typing into' 20) 'the person can type a line and see it done'
Shot '08-first-request-dark'
Check (LogHas 'task finished: verified' 40) 'the first task is done, and checked'
Shot '08b-first-task-done-dark'
Check (LogLacks 'approval asked') 'and nothing was asked on the way'
$note = Get-Process notepad -ErrorAction SilentlyContinue | Where-Object MainWindowHandle | Select-Object -First 1
if ($note) { (New-Object -ComObject WScript.Shell).AppActivate($note.Id) | Out-Null; Start-Sleep -Milliseconds 600 }
$wrote = Notepad-Text
$results.Add("INFO Notepad holds: $wrote")
Check ($wrote -match 'Hello from Flick') 'and Notepad really holds the words'
Kill-Notepad

# Light, with what a screen reader uses, and saying no to the microphone.
Set-Microphone Deny Allow Allow
Set-Setting 'welcomed' $false
$flick = Start-Flick ($fake + @{ FLICK_THEME = 'light'; FLICK_FAKE_SIGNED_OUT = '1' })
Check (Stage '^SignIn' 10) 'light: asked to sign in'
$heard = @(Reader | ForEach-Object { "$($_.Current.ControlType.ProgrammaticName -replace '.*\.') '$($_.Current.Name)'" })
$results.Add("INFO a screen reader finds: $($heard -join ' | ')")
Check (($heard -join '|') -match "Button 'Sign in with ChatGPT'" -and ($heard -join '|') -match "Text 'Tell your PC what to do") 'a screen reader can read the step and its button'
Check (Invoke-Button 'Sign in with ChatGPT') 'and press it'
Check (Stage '^Microphone\(Device' 15) 'light: the microphone is off for the whole PC'
Start-Sleep -Milliseconds 1700
Shot '09-microphone-light' 0
Check (Press 'settings' 'SetupAgent') 'light: open the microphone settings'
Check (Bar 'Device') 'light: the bar is there'
Shot '10-bar-light' 1500
Check (Press 'settings' 'SetupSkip') 'not now'
Check (Stage '^Ready' 5) 'light: skipping goes on to the end'
Shot '11-ready-light'
Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -Force
$flick = Start-Flick ($fake + @{ FLICK_THEME = 'light' })
Check (Stage '^Ready' 10) 'and it does not ask again'
Check (Invoke-Button 'Open Flick and try it') 'finish with a screen reader'
Check (Pill-Ready) 'the pill is ready to type in'
Composer

# Later: the microphone is off when Talk is pressed.
Mark
CallKey
Check (LogHas 'the microphone is off in Windows' 5) 'Talk with the microphone off'
Check (Stage '^Microphone\(Device' 5) 'shows the way to turn it on instead of failing'
Mark
Set-Microphone Allow Allow Allow
Check (LogHas 'the microphone is on' 5) 'and once it is on'
Check ($null -ne (Hit 'pill' 'EndCall' 6)) 'the call starts by itself'
Shot '12-call-light'

# By keyboard alone, without motion.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $false; Set-Setting 'typing_only' $false
Set-Setting 'approved' @()   # so it asks again
$flick = Start-Flick ($fake + @{ FLICK_THEME = 'dark'; FLICK_FAKE_SIGNED_OUT = '1'; FLICK_REDUCED_MOTION = '1' })
Check (Stage '^SignIn' 10) 'keyboard: asked to sign in'
[In]::Setup(0x0D)
Check (Stage '^Ready' 15) 'keyboard: Return signs in, and it goes on to the end'
[In]::Setup(0x09); [In]::Setup(0x09); [In]::Setup(0x09)   # past close and the practice button, to the example
Shot '13-keyboard-dark'
Mark
[In]::Setup(0x0D)
Check (LogHas 'task finished: verified' 40) 'keyboard: Tab and Return pick an example'
Kill-Notepad

# A saved Claude choice must not start a different provider if Claude Code was removed.
$isolated = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
'{"welcomed":true,"model":"claude-haiku"}' | Set-Content (Join-Path $isolated 'settings.json') -Encoding ascii
$pathBefore = $env:PATH; $profileBefore = $env:USERPROFILE
try {
    $flick = Start-Flick @{
        FLICK_TEST_HITS = '1'; FLICK_DATA = $isolated.FullName; FLICK_LOCAL = $local; FLICK_PORTABLE = '1'
        PATH = "$env:WINDIR\System32"; USERPROFILE = $isolated.FullName; FLICK_CODEX = (Join-Path $isolated 'absent.exe')
    }
} finally { $env:PATH = $pathBefore; $env:USERPROFILE = $profileBefore }
Check (Stage '^Trouble.*Claude' 5) 'a missing Claude installation is explained'
Check ($null -ne (Hit 'settings' 'SetupCodex' 2)) 'switching to ChatGPT is a choice'
Check ((LogLacks 'started codex') -and (LogLacks 'fetching the helper')) 'no other provider is started or downloaded'
Check (Press 'settings' 'SetupAgent') 'Claude can be tried again'
Check ((Stage '^Trouble.*Claude' 5) -and (LogLacks 'fetching the helper')) 'retry stays with Claude'
Shot '13-missing-claude'

# ------------------------------------------------------------------ taking it away
Set-ItemProperty $runKey -Name Flick -Value $atSignIn
$gone = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSScriptRoot/../Install.ps1`"", '-Uninstall' -PassThru
$sure = $null
for ($i = 0; $i -lt 40 -and -not $sure; $i++) {
    Start-Sleep -Milliseconds 300
    $sure = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::NameProperty), 'Remove'))
}
Shot '14-remove'
Check ($null -ne $sure) 'it asks before removing'
if ($sure) { $sure.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() }
Check (Wait-Gone $installDir 25) 'Flick is gone'
Check (-not (Test-Path $menuLink) -and -not (Test-Path $uninstallKey) -and -not (Test-Path $desktopLink) -and $null -eq (RunValue)) 'and so is every way to open it'
Check (-not (Test-Path (Join-Path $local 'codex'))) 'and what it fetched'
Check (Test-Path $settingsFile) 'settings are kept'
Shot '15-removed'
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
# Coming back later puts it on the desktop again.
$r = Line 'powershell' "$here/latest.txt"
Check ($r.Ok -and (Have $sum) -and (Test-Path $desktopLink)) 'and it can come back, desktop icon and all'
Run-Exe $installed @('--uninstall', '--quiet') | Out-Null
Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue

$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

param([string]$From)
# The real install line from main's README, on a clean PC, over a running 0.10.0 and over one that is closed.
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory out -Force | Out-Null
$app = "$env:LOCALAPPDATA\Programs\Flick\Flick.exe"
$line = 'https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/Install.ps1'
$bad = 0
function Check($ok, $what) { if ($ok) { "PASS $what" } else { "FAIL $what"; $script:bad++ } }
function Sum($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() }
$old = 'd522977c2308a677517dafc741f4bb5d08ae967ef0d007cd7028cae6bc135fcd'
$settings = "$env:APPDATA\Flick", "$env:LOCALAPPDATA\Flick"
if ($From -ne 'clean') {
    Invoke-WebRequest 'https://github.com/SrihariPHS/Flick/releases/download/windows-native-13/Flick-Windows-x64.exe' -UseBasicParsing -OutFile old.exe
    Check ((Sum old.exe) -eq $old) 'the old download is 0.10.0'
    $env:FLICK_NO_LAUNCH = '1'; (Start-Process .\old.exe '--quiet' -PassThru -Wait).ExitCode; Remove-Item Env:FLICK_NO_LAUNCH
    Check ((Sum $app) -eq $old) '0.10.0 is installed'
    Start-Process $app; Start-Sleep 8
    Check (@(Get-Process Flick -ErrorAction SilentlyContinue).Count -ge 1) '0.10.0 runs'
    if ($From -eq 'closed') { Stop-Process -Name Flick -Force; Start-Sleep 1 }
    $before = Get-ChildItem $settings -Recurse -File -ErrorAction SilentlyContinue | Select-Object -Expand FullName
}
if (Test-Path new) {
    # Not published yet: the same script, given this list and this folder instead of GitHub's.
    New-Item -ItemType Directory www\windows-native-14 -Force | Out-Null
    Copy-Item (Get-ChildItem new -Recurse -Filter Flick-Windows-x64.exe).FullName www\windows-native-14\
    $want = Sum www\windows-native-14\Flick-Windows-x64.exe
    Set-Content www\latest.txt "windows-x64 0.10.1 windows-native-14 $want Flick-Windows-x64.exe" -Encoding ascii
    Start-Process python '-m http.server 8765 --bind 127.0.0.1 --directory www' -WindowStyle Hidden; Start-Sleep 3
    $env:FLICK_LATEST = 'http://127.0.0.1:8765/latest.txt'; $env:FLICK_DOWNLOADS = 'http://127.0.0.1:8765'
} else {
    $rows = @((Invoke-WebRequest 'https://raw.githubusercontent.com/SrihariPHS/Flick/main/latest.txt' -UseBasicParsing).Content -split "`n" | Where-Object { $_ -match '^windows-x64 0\.10\.1 windows-native-14 ' })
    Check ($rows.Count -eq 1) 'main names 0.10.1 once'
    $want = ($rows[0] -split ' ')[3]
    foreach ($f in 'Flick-Windows-x64.exe', 'Install.ps1', 'VoicePack.ps1') {
        $u = "https://github.com/SrihariPHS/Flick/releases/download/windows-native-14/$f"
        Invoke-WebRequest $u -UseBasicParsing -OutFile "out-$f"; Invoke-WebRequest "$u.sha256" -UseBasicParsing -OutFile "out-$f.sha256"
        Check ((Get-Content "out-$f.sha256") -match (Sum "out-$f")) "$f matches its checksum"
    }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
Invoke-RestMethod $line | Invoke-Expression *>&1 | Tee-Object out\said.txt
"took $([math]::Round($clock.Elapsed.TotalSeconds,1)) s"
Check ((Test-Path $app) -and (Sum $app) -eq $want) 'the new Flick is in place'
Check ((Get-Content out\said.txt -Raw) -match 'Done\.') 'the line says it is done'
Start-Sleep 6
$now = @(Get-Process Flick -ErrorAction SilentlyContinue)
Check ($now.Count -eq 1) "one Flick runs ($($now.Count))"
Check (@($now | Where-Object Path -eq $app).Count -eq 1) 'and it is the installed one'
Check ((Get-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* | Where-Object DisplayName -match '^Flick').DisplayVersion -eq '0.10.1') 'Windows lists 0.10.1'
if ($before) { $gone = $before | Where-Object { $_ -match 'settings|config' -and -not (Test-Path $_) }; Check (-not $gone) "settings are still there $gone" }
Invoke-RestMethod $line | Invoke-Expression *>&1 | Tee-Object out\again.txt
Check ((Get-Content out\again.txt -Raw) -match 'already on this PC') 'the line again changes nothing'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$s = [Windows.Forms.SystemInformation]::VirtualScreen; $b = New-Object Drawing.Bitmap $s.Width, $s.Height
[Drawing.Graphics]::FromImage($b).CopyFromScreen($s.Location, [Drawing.Point]::Empty, $s.Size); $b.Save("$PWD\out\screen.png")
Copy-Item "$env:LOCALAPPDATA\Flick\*.log" out -ErrorAction SilentlyContinue
if ($bad) { "$bad failed"; exit 1 }

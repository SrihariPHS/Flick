# Installs the built Flick.exe on a CI runner, drives it with real input, takes screenshots
# and checks what happened. The provider is Flick's fake agent: nothing here signs in,
# sends a message or changes anything outside the runner.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$Exe = (Resolve-Path $Exe).Path
$results = [System.Collections.Generic.List[string]]::new()
$failures = 0

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class In {
    [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint data; public uint dwFlags; public uint time; public IntPtr extra; }
    [StructLayout(LayoutKind.Explicit)] public struct U { [FieldOffset(0)] public KEYBDINPUT k; [FieldOffset(0)] public MOUSEINPUT m; }
    [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public U u; }
    [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] i, int size);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    // Windows dialogs the runner itself raises (paging file, crash reports) take the foreground
    // and swallow clicks. Close them; they have nothing to do with Flick.
    public static int CloseStray() {
        int n = 0;
        if (Front() == "Start" || Front() == "Search") { Chord(new ushort[] { 0x1B }); System.Threading.Thread.Sleep(300); n++; }
        foreach (var t in new[] { "System Properties", "Performance Options", "Windows Error Reporting", "Problem Reporting" }) {
            for (var h = FindWindow("#32770", t); h != IntPtr.Zero && n < 10; h = FindWindow("#32770", t)) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); System.Threading.Thread.Sleep(150); n++; }
        }
        return n;
    }
    static INPUT Key(ushort vk, bool up, bool ext) { var i = new INPUT(); i.type = 1; i.u.k.wVk = vk; i.u.k.dwFlags = (up ? 2u : 0u) | (ext ? 1u : 0u); return i; }
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    public static int AppPid;
    static void RequirePill() {
        uint pid;
        var h = GetForegroundWindow();
        GetWindowThreadProcessId(h, out pid);
        if (pid != AppPid || Front() != "Flick pill" || h != GetForegroundWindow())
            throw new InvalidOperationException("Stopped test input because Flick lost focus to '" + Front() + "' (process " + pid + ").");
    }
    public static void Chord(ushort[] keys) {
        if (keys.Length == 1 && keys[0] == 0x0D) RequirePill();
        var l = new System.Collections.Generic.List<INPUT>();
        foreach (var k in keys) l.Add(Key(k, false, k == 0x27 || k == 0x25));
        for (int j = keys.Length - 1; j >= 0; j--) l.Add(Key(keys[j], true, keys[j] == 0x27 || keys[j] == 0x25));
        SendInput((uint)l.Count, l.ToArray(), Marshal.SizeOf(typeof(INPUT)));
    }
    public static void Type(string s) {
        foreach (char c in s) {
            RequirePill();
            var a = new INPUT(); a.type = 1; a.u.k.wScan = c; a.u.k.dwFlags = 4;
            var b = a; b.u.k.dwFlags = 6;
            SendInput(2, new[] { a, b }, Marshal.SizeOf(typeof(INPUT)));
            System.Threading.Thread.Sleep(8);
        }
    }
    public static void Click(int x, int y) {
        SetCursorPos(x, y);
        System.Threading.Thread.Sleep(60);
        var d = new INPUT(); d.type = 0; d.u.m.dwFlags = 2;
        var u = new INPUT(); u.type = 0; u.u.m.dwFlags = 4;
        SendInput(2, new[] { d, u }, Marshal.SizeOf(typeof(INPUT)));
    }
    // A click from a hand that slides a little before letting go.
    public static void Drift(int x, int y, int dx, int dy) {
        Move(x, y);
        System.Threading.Thread.Sleep(80);
        var input = new INPUT(); input.u.m.dwFlags = 2;
        SendInput(1, new[] { input }, Marshal.SizeOf(typeof(INPUT)));
        for (int i = 1; i <= 4; i++) { System.Threading.Thread.Sleep(18); Move(x + dx * i / 4, y + dy * i / 4); }
        input.u.m.dwFlags = 4;
        SendInput(1, new[] { input }, Marshal.SizeOf(typeof(INPUT)));
        System.Threading.Thread.Sleep(350);
    }
    public static void Drag(int x, int y, int dx, int dy) {
        Move(x,y);
        System.Threading.Thread.Sleep(100);
        var input = new INPUT(); input.u.m.dwFlags = 2;
        SendInput(1,new[] { input }, Marshal.SizeOf(typeof(INPUT)));
        for(int i=1;i<=12;i++) {
            System.Threading.Thread.Sleep(24);
            Move(x+dx*i/12,y+dy*i/12);
        }
        System.Threading.Thread.Sleep(100);
        input.u.m.dwFlags = 4;
        SendInput(1,new[] { input }, Marshal.SizeOf(typeof(INPUT)));
        System.Threading.Thread.Sleep(450);
    }
    public static void Move(int x, int y) { SetCursorPos(x, y); }
    // Windows counts only real input as someone being there.
    public static void Nudge() { var i = new INPUT(); i.u.m.dwFlags = 1; i.u.m.dx = 1; SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT))); }
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
    public static void Shift(string title, int dx, int dy) { RECT r; var h = FindWindow(null, title); if (GetWindowRect(h, out r)) SetWindowPos(h, IntPtr.Zero, r.L + dx, r.T + dy, 0, 0, 0x15); }
    public static bool Shown(string title) { return FindWindow(null, title) != IntPtr.Zero; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static bool Apart(string a, string b, int edge) { RECT p, q; if (!GetWindowRect(FindWindow(null, a), out p) || !GetWindowRect(FindWindow(null, b), out q)) return false; return p.R - edge <= q.L + edge || q.R - edge <= p.L + edge || p.B - edge <= q.T + edge || q.B - edge <= p.T + edge; }
    public static string Front() { var s = new System.Text.StringBuilder(256); GetWindowText(GetForegroundWindow(), s, 256); return s.ToString(); }
}
'@

function Shot([string]$name, [int]$delay = 450) {
    if ([In]::CloseStray() -gt 0) { $results.Add("INFO closed a stray Windows dialog before $name") }
    if ($delay) { Start-Sleep -Milliseconds $delay }
    $w = [In]::GetSystemMetrics(78); $h = [In]::GetSystemMetrics(79)
    $x = [In]::GetSystemMetrics(76); $y = [In]::GetSystemMetrics(77)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $Out "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Host "shot $name"
}
function Check([bool]$ok, [string]$what) {
    if ($ok) { $results.Add("PASS $what") } else { $results.Add("FAIL $what"); $script:failures++ }
    # Written as it goes, so a run that's cut short still shows how far it got.
    $results | Set-Content (Join-Path $Out 'results.txt')
    $l = Join-Path $env:LOCALAPPDATA 'Flick\flick.log'
    if (Test-Path $l) { Copy-Item $l (Join-Path $Out 'flick.log') -ErrorAction SilentlyContinue }
    Write-Host ($(if ($ok) { 'PASS' } else { 'FAIL' }) + " $what")
}
$local = Join-Path $env:LOCALAPPDATA 'Flick'
$log = Join-Path $local 'flick.log'
$hits = Join-Path $local 'hits.json'
$settingsFile = Join-Path $env:APPDATA 'Flick\settings.json'

# Every log check reads only what was written after the last Mark, so a line from an
# earlier step can never pass a later check.
$script:mark = 0
function ReadLog() {
    if (-not (Test-Path $log)) { return '' }
    try {
        $fs = [System.IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        $r = New-Object System.IO.StreamReader($fs)
        $t = $r.ReadToEnd(); $r.Dispose(); return $t
    } catch { return '' }
}
function Mark() { $script:mark = (ReadLog).Length }
function Fresh() {
    $t = ReadLog
    if ($t.Length -lt $script:mark) { $script:mark = 0 }   # the log rotated
    return $t.Substring($script:mark)
}
function LogHas([string]$text, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        if ((Fresh) -match [regex]::Escape($text)) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
function LogCount([string]$text) { ([regex]::Matches((Fresh), [regex]::Escape($text))).Count }
function LogLacks([string]$text) { -not ((Fresh) -match [regex]::Escape($text)) }

# Hits come from the last frame Flick drew. After a click, `$after` makes Hit wait for a
# frame drawn after that click, so a button from before can't be pressed twice.
function Hit([string]$surface, [string]$act, [int]$seconds = 15, [datetime]$after = [datetime]::MinValue) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $hits) -and ((Get-Item $hits).LastWriteTime -gt $after)) {
            try {
                $j = Get-Content $hits -Raw | ConvertFrom-Json
                $h = @($j.$surface) | Where-Object { $_.act -eq $act } | Select-Object -First 1
                if ($h) { return $h }
            } catch {}
        }
        Start-Sleep -Milliseconds 200
    }
    return $null
}
$script:pressed = [datetime]::MinValue
function Press([string]$surface, [string]$act, [datetime]$after = [datetime]::MinValue) {
    if ([In]::CloseStray() -gt 0) { $results.Add('INFO closed a stray Windows dialog'); Start-Sleep -Milliseconds 300 }
    $h = Hit $surface $act 15 $after
    if ($h) { $script:pressed = Get-Date; [In]::Click($h.x, $h.y); Start-Sleep -Milliseconds 400; return $true }
    Write-Host "no $act on $surface"; return $false
}
function Phase() { try { (Get-Content $hits -Raw | ConvertFrom-Json).phase } catch { '' } }
$installed = Join-Path $env:LOCALAPPDATA 'Programs\Flick\Flick.exe'
$installDir = Split-Path $installed
$menuLink = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Flick.lnk'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Flick'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
function RunValue() { (Get-ItemProperty $runKey -Name Flick -ErrorAction SilentlyContinue).Flick }
$script:drop = $false
function Start-Flick([hashtable]$envs, [string[]]$extra = @()) {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    # Each run starts with no remembered sends or deletes, so its prompts are its own.
    if (Test-Path $settingsFile) {
        $j = Get-Content $settingsFile -Raw | ConvertFrom-Json
        if ($j.approved) {
            $j.approved = @($j.approved | Where-Object { -not $_.StartsWith('allow|') })
            [System.IO.File]::WriteAllText($settingsFile, ($j | ConvertTo-Json -Depth 6))
        }
    }
    # The other checks press buttons on the open pill. The drop has checks of its own.
    if (Test-Path $settingsFile) { Set-Setting 'pill_drop' $script:drop }
    if (Test-Path $hits) { Remove-Item $hits -Force }
    Mark
    foreach ($k in $envs.Keys) { Set-Item -Path "Env:$k" -Value $envs[$k] }
    [In]::CloseStray() | Out-Null
    $p = Start-Process -FilePath $installed -ArgumentList $extra -PassThru
    [In]::AppPid = $p.Id
    foreach ($k in $envs.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
    return $p
}
function Set-Setting([string]$name, $value) {
    $j = if (Test-Path $settingsFile) { Get-Content $settingsFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
    $j | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force
    [System.IO.File]::WriteAllText($settingsFile, ($j | ConvertTo-Json -Depth 6))
}
# What the pill says and how big it is, from the last frame it drew.
function Pill() { for ($i = 0; $i -lt 10; $i++) { try { return Get-Content $hits -Raw | ConvertFrom-Json } catch { Start-Sleep -Milliseconds 60 } } }
# Makes sure the pill has the keyboard before typing into it.
function Focus-Composer() {
    for ($i = 0; $i -lt 3; $i++) {
        if ([In]::Front() -eq 'Flick pill') { return $true }
        $h = Hit 'pill' 'Field' 2
        if ($h) { [In]::Click($h.x, $h.y); Start-Sleep -Milliseconds 300 }
    }
    return ([In]::Front() -eq 'Flick pill')
}
function Composer() {
    for ($i = 0; $i -lt 2; $i++) {
        if ([In]::Front() -eq 'Flick pill' -and (Hit 'pill' 'Field' 1)) { return }
        [In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 700
        if (Hit 'pill' 'Field' 2) { break }
    }
    Focus-Composer | Out-Null
}
function Settings-Box([int]$page = 1) {
    Composer
    [In]::Chord([uint16[]]@(0x11, 0xBC)); Start-Sleep -Milliseconds 500
    if ($page -ne 1) { Press 'settings' "Page($page)" | Out-Null }
    return ($null -ne (Hit 'settings' 'Back' 4))
}
function CallKey() { [In]::Chord([uint16[]]@(0x11, 0x12, 0xBE)); Start-Sleep -Milliseconds 700 }
function Run-Exe([string]$path, [string[]]$args2, [hashtable]$envs = @{}) {
    foreach ($k in $envs.Keys) { Set-Item -Path "Env:$k" -Value $envs[$k] }
    $p = Start-Process -FilePath $path -ArgumentList $args2 -PassThru
    foreach ($k in $envs.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
    # A run that waits on a dialog or hangs fails its check instead of stalling the job.
    if (-not $p.WaitForExit(60000)) { Shot "hung-$(Split-Path $path -Leaf)"; $p.Kill(); return -999 }
    return $p.ExitCode
}
function Wait-Gone([string]$path, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if (-not (Test-Path $path)) { return $true }; Start-Sleep -Milliseconds 250 }
    return $false
}
function Notepad-Text() {
    # Notepad has the keyboard here: select everything and copy it, which works in every Notepad.
    Set-Clipboard -Value 'nothing was copied'
    [In]::Chord([uint16[]]@(0x11, 0x41)); Start-Sleep -Milliseconds 200
    [In]::Chord([uint16[]]@(0x11, 0x43)); Start-Sleep -Milliseconds 400
    return [string](Get-Clipboard -Raw)
}
function Kill-Notepad() { Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }

# Transparency on, so the glass can be seen. The theme comes from FLICK_THEME per run.
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
New-Item -Path $personalize -Force | Out-Null
Set-ItemProperty -Path $personalize -Name EnableTransparency -Value 1 -Type DWord
# A busy, colourful backdrop shows whether the blur is real.
$wall = Join-Path $Out 'backdrop.bmp'
$bmp = New-Object System.Drawing.Bitmap 1920, 1080
$g = [System.Drawing.Graphics]::FromImage($bmp)
for ($i = 0; $i -lt 24; $i++) {
    $c = [System.Drawing.Color]::FromArgb(255, (40 + $i * 9) % 255, (200 - $i * 7) % 255, (90 + $i * 13) % 255)
    $g.FillRectangle((New-Object System.Drawing.SolidBrush $c), $i * 80, 0, 80, 1080)
}
$font = New-Object System.Drawing.Font 'Segoe UI', 64
$g.DrawString('Flick on Windows · backdrop test', $font, [System.Drawing.Brushes]::White, 40, 30)
$g.DrawString('Flick on Windows · backdrop test', $font, [System.Drawing.Brushes]::Black, 40, 900)
$bmp.Save($wall, [System.Drawing.Imaging.ImageFormat]::Bmp); $g.Dispose(); $bmp.Dispose()
Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class Wall { [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int SystemParametersInfo(int a, int b, string c, int d); }'
[Wall]::SystemParametersInfo(20, 0, $wall, 3) | Out-Null
# Some runner images open Windows' first-run privacy screen on top of everything, which takes
# the keyboard and mouse. Turn it off and close any stray window before driving Flick.
New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' -Force -ErrorAction SilentlyContinue | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' -Name DisablePrivacyExperience -Value 1 -Type DWord -ErrorAction SilentlyContinue
$keep = 'explorer', 'pwsh', 'powershell', 'conhost', 'WindowsTerminal', 'OpenConsole', 'Runner.Listener', 'Runner.Worker', 'TextInputHost', 'SearchHost', 'StartMenuExperienceHost', 'ShellExperienceHost', 'SystemSettings'
foreach ($w in Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Id -ne $PID }) {
    $results.Add("INFO window at start: $($w.ProcessName) '$($w.MainWindowTitle)'")
    if ($keep -notcontains $w.ProcessName) { Stop-Process -Id $w.Id -Force -ErrorAction SilentlyContinue }
}
# The privacy screen is a UWP page: its window belongs to its host, not to a process of its
# own, so close the hosts by name too.
Get-Process -Name 'CloudExperienceHost', 'CloudExperienceHostBroker', 'UserOOBEBroker', 'WWAHost', 'ApplicationFrameHost' -ErrorAction SilentlyContinue | ForEach-Object {
    $results.Add("INFO closed first-run host: $($_.ProcessName)")
    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
}
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 1

# ------------------------------------------------------------------ install
$quietNoLaunch = @{ FLICK_NO_LAUNCH = '1' }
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

# The hosted ARM image keeps opening a "WSL must be updated" console over the desktop, at login
# and again minutes later. Start a program that exits at once in its place, then close any open one.
if ($Exe.EndsWith('arm64.exe')) {
    $wsl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\wsl.exe'
    New-Item -Path $wsl -Force | Out-Null
    Set-ItemProperty -Path $wsl -Name Debugger -Value "$env:SystemRoot\System32\systray.exe"
    foreach ($p in Get-CimInstance Win32_Process -Filter "Name = 'wsl.exe'") {
        $from = Get-Process -Id $p.ParentProcessId -ErrorAction SilentlyContinue
        $results.Add("INFO closed a WSL prompt started by $($from.ProcessName)")
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2
    (New-Object -ComObject Shell.Application).MinimizeAll()
    Start-Sleep -Seconds 1
}
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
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
    Check (LogHas 'approval asked' 20) "the example starts at once ($look)"
    Shot "00j-first-request-$look"
    Press 'pill' 'Deny' | Out-Null
    Check (LogHas 'task finished' 20) "and it can be turned down ($look)"
    Kill-Notepad
}
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'welcomed' $false

# ------------------------------------------------------------------ text loop, dark
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Check (-not $flick.HasExited) 'Flick starts and stays running'
Check (LogHas 'starting') 'Flick logs its start'
Check ($null -ne (Hit 'settings' 'SetupDone' 5)) 'first run opens setup'
Shot '01-first-run-setup-dark'
Check (Press 'settings' 'SetupDone') 'finish setup'
Check (Focus-Composer) 'the pill is ready to type in after setup'
Check ($null -eq (Hit 'settings' 'SetupDone' 1)) 'the setup box has gone'
Shot '01b-after-setup'

# ------------------------------------------------------------------ only you dismiss it
[In]::Type('half a thought')
[In]::Click(60, 400)
Start-Sleep -Seconds 6
$s = Pill
Check ($s.visible -and $s.draft -eq 'half a thought') 'looking elsewhere leaves the pill and the draft'
Check ([In]::Front() -ne 'Flick pill') 'the other app has the keyboard'
Check ((Focus-Composer) -and (Pill).draft -eq 'half a thought') 'one click goes back to typing'
[In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 400
Check (-not (Pill).visible) 'Escape hides the pill'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 700
Check ((Pill).visible -and (Pill).draft -eq 'half a thought' -and [In]::Front() -eq 'Flick pill') 'the shortcut brings it back with the draft'
Check (Press 'pill' 'Close') 'the close button can be pressed'
Check (-not (Pill).visible) 'one press closes the pill'
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27))
Start-Sleep -Milliseconds 65
[In]::Chord([uint16[]]@(0x1B))
Start-Sleep -Milliseconds 65
[In]::Chord([uint16[]]@(0x11, 0x12, 0x27))
Start-Sleep -Milliseconds 500
Check (Focus-Composer) 'reopen during exit restores focus'
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x2E))
Shot '01b-reopened'

# ------------------------------------------------------------------ settings
Check (Settings-Box) 'open settings from the pill'
[In]::Click(60, 400)
Start-Sleep -Milliseconds 500
Check ($null -ne (Hit 'settings' 'Back' 2)) 'settings stay open while you look elsewhere'
Shot '01c-settings-dark'
$toggle = Hit 'settings' 'Option(403)' 3
if ($toggle) {
    $frames = foreach ($frame in 0..8) { New-Object System.Drawing.Bitmap 100,64 }
    [In]::Click($toggle.x,$toggle.y)
    foreach ($bmp in $frames) {
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen(($toggle.x+143), ($toggle.y-32), 0, 0, $bmp.Size)
        $g.Dispose()
        Start-Sleep -Milliseconds 25
    }
    for ($i=0; $i -lt $frames.Count; $i++) {
        $frames[$i].Save((Join-Path $Out "motion-$i.png"),[System.Drawing.Imaging.ImageFormat]::Png)
        $frames[$i].Dispose()
    }
    Start-Sleep -Milliseconds 300
    Check (Press 'settings' 'Option(403)') 'turn the private session off again'
} else { Check $false 'the private session switch is available' }
Check (Press 'settings' 'Page(2)') 'open voice preferences'
Check (Press 'settings' 'Option(406)') 'switch to local dictation'
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).offline -eq $true) 'local dictation preference persists'
Shot '01d-voice-dark'
Check (Press 'settings' 'Option(406)') 'restore online speech'
Check (Press 'settings' 'Page(3)') 'open agent preferences'
Shot '01e-agent-dark'
Check (Press 'settings' 'Page(4)') 'open memory'
Shot '01f-library'
Check (Press 'settings' 'NewNote') 'start a local note in the pill'
Check ($null -eq (Hit 'settings' 'Back' 1)) 'settings make way for the pill'
[In]::Type('I prefer short replies')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 450
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).memories -contains 'I prefer short replies') 'a user note is saved locally'
Shot '01f-brief-reply'
Check (Settings-Box 4) 'reopen memory'
Check (Press 'settings' 'NewRoutine') 'start a named shortcut'
[In]::Type('Morning to open Notepad and open YouTube')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 500
Check ((Get-Content $settingsFile -Raw | ConvertFrom-Json).routines[0].apps.Count -eq 2) 'shortcut saves two launch steps without running them'
Check ($null -eq (Hit 'pill' 'ClearHint' 1)) 'the example goes once the shortcut is saved'
Check (Settings-Box 4) 'inspect saved entries'
Shot '01f-saved'
Check (Press 'settings' 'Back') 'close settings'
Composer
[In]::Type('Show a popup saying Review the draft')
[In]::Chord([uint16[]]@(0x0D))
Shot '01g-popup'
Check ([In]::Apart('Flick note', 'Flick pill', 16)) 'the pill leaves the pop-up note clear'
Composer
[In]::Type('Dismiss popup')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 400
Composer
Check ($null -eq (Hit 'pill' 'Send' 2)) 'Send is off while the box is empty'
[In]::Type('Open Notepad and type hello from Flick')
Check ($null -ne (Hit 'pill' 'Send' 3)) 'Send turns on once there is text'
Shot '02-typed-dark'
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=false scope=true') 'asks before opening an app'
Shot '03-approval-open-dark'
Mark
Check (Press 'pill' 'Allow') 'Always allow can be pressed'
Check (LogHas 'approval answered: allow=true' 5) 'the press answers the prompt'
for ($i = 0; $i -lt 4; $i++) {
    # Only a prompt drawn after the last press counts.
    if (Hit 'pill' 'Allow' 4 $script:pressed) { Shot "04-approval-step-$i-dark"; Press 'pill' 'Allow' $script:pressed | Out-Null }
}
Check (LogHas 'task finished: verified' 30) 'Notepad task is verified from what Flick saw'
Shot '05-done-dark'
Check ([In]::Front() -ne 'Flick pill') 'the pill leaves the keyboard with your app'
Start-Sleep -Seconds 6
Check ((Pill).visible -and (Pill).words -ne '') 'the result stays until you dismiss it'
Check ($null -ne (Get-Process notepad -ErrorAction SilentlyContinue)) 'Notepad really opened'
# What really landed in the document, not what anyone says did.
$want = 'Hello from Flick: "100% (caf' + [char]0xE9 + ')" ' + [char]0x2713 + ' ' + [char]::ConvertFromUtf32(0x1F600)
$typed = Notepad-Text
$results.Add("INFO Notepad holds: $typed")
Check ($typed.Trim() -ceq $want) 'every character typed into Notepad is the right one'
Kill-Notepad

# ------------------------------------------------------------------ Send waits, Deny stops it
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'Send waits for approval'
Start-Sleep -Milliseconds 600
Shot '06-send-approval-dark'
Mark
Check (Press 'pill' 'Deny') 'Deny can be pressed'
Check (LogHas 'approval answered: allow=false' 5) 'Deny answers the prompt'
Check (LogHas 'task finished: blocked' 20) 'Deny stops the step and the result says so'
Shot '07-denied-dark'

# ------------------------------------------------------------------ an allowed send is remembered
# Nothing is really sent: the fake presses a Send that Notepad doesn't have.
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'a send asks while none is remembered'
Check (Press 'pill' 'Allow') 'Always allow can be pressed for a send'
Check (LogHas 'approval answered: allow=true' 5) 'allowing the send answers the prompt'
Check (LogHas 'task finished' 20) 'the allowed send finishes'
Check ((Get-Content $settingsFile -Raw) -match 'allow\|send\|notepad') 'the allowed send is saved for Notepad'
Composer
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval remembered: allow|send|notepad' 20) 'the next send in Notepad goes without asking'
Check (LogHas 'task finished' 20) 'the remembered send finishes'
Check (LogLacks 'approval asked') 'the remembered send asks nothing'

# ------------------------------------------------------------------ drawing is measured, not assumed
$canvas = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'canvas.ps1') -PassThru
# It takes the keyboard when it opens, which is slow on ARM, so the pill has to come after it.
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Canvas')) { Start-Sleep -Milliseconds 250 }
Check ([In]::Shown('Flick Canvas')) 'the drawing window opens'
Start-Sleep -Seconds 1
Composer
[In]::Type('drawing fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
for ($i = 0; $i -lt 3; $i++) { if (Hit 'pill' 'Allow' 3 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Check (LogHas 'task finished: reported' 30) 'strokes that drew and one that drew nothing are told apart'
Shot '07b-drawing'
Stop-Process -Id $canvas.Id -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ every kind of control, judged by what reached it
$heard = Join-Path $env:TEMP 'flick-controls.json'; Remove-Item $heard -ErrorAction SilentlyContinue
$panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'controls.ps1'), '-Log', $heard -PassThru
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Controls')) { Start-Sleep -Milliseconds 250 }
Start-Sleep -Seconds 1
Composer
[In]::Type('controls fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
for ($i = 0; $i -lt 3; $i++) { if (Hit 'pill' 'Allow' 3 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Check (LogHas 'task finished: reported' 40) 'the controls task finishes, and a missing option lists the real ones'
Shot '07b2-controls'
$got = if (Test-Path $heard) { Get-Content $heard -Raw | ConvertFrom-Json } else { $null }
$results.Add("INFO the controls heard: $(if ($got) { $got | ConvertTo-Json -Compress })")
Check ($got.size -eq 'Extra Large') 'a drop-down takes the option asked for'
Check ($got.agree -eq $true) 'a checkbox is switched on'
Check ($got.volume -eq 40) 'a slider goes to the number asked for'
Check ($got.opened -eq 'beta.txt') 'a double click opens the item'
Check ($got.key -eq 'multiply') 'the multiply key answers to its symbol'
Check ($got.menu -eq 'Archive') 'a right click opens the menu and its item is chosen'
function Body([string]$path) { if (Test-Path $path) { (Get-Content $path -Raw).Trim() } else { '(no such file)' } }
# A dialog that is only about to open, in the same batch as the keys that open it. Saving over a file asks first.
$folder = Join-Path $env:TEMP 'flick saved here'; Remove-Item $folder -Recurse -ErrorAction SilentlyContinue
New-Item -ItemType Directory $folder | Out-Null
$plum = Join-Path $folder 'plum.txt'; Remove-Item (Join-Path $env:TEMP 'flick-saving.log') -ErrorAction SilentlyContinue
Composer
[In]::Type('saving fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
if (LogHas 'approval asked: confirm=false' 40) { Press 'pill' 'Allow' $script:pressed | Out-Null }   # to read the window
$asked = LogHas 'approval asked: confirm=true' 30
Shot '07b3-replace'
$results.Add("INFO saving: $(Get-Content (Join-Path $env:TEMP 'flick-saving.log') -Raw -ErrorAction SilentlyContinue)")
Check ((Body $plum) -eq 'save 1') 'a new file is saved into the folder named, in one go with the dialog'
Check $asked 'saving over a file asks first'
Check (Press 'pill' 'Deny' $script:pressed) 'the question can be denied'
Check (LogHas 'task finished: blocked' 20) 'a denied replacement stops there'
Check ((Body $plum) -eq 'save 1') 'the file that was there is unchanged'
Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ files by name
$names = Join-Path $env:TEMP 'flick names'; Remove-Item $names -Recurse -ErrorAction SilentlyContinue
New-Item -ItemType Directory (Join-Path $names 'Old') -Force | Out-Null
foreach ($n in 'a.txt', 'b.txt', 'words.md') { Set-Content (Join-Path $names $n) $n }
Set-Content (Join-Path $names 'tool.cmd') ('echo ran > "' + (Join-Path $names 'ran.txt') + '"')
# As Windows comes: the endings it knows are hidden.
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' HideFileExt 1
$fileLog = Join-Path $env:TEMP 'flick-files.log'; Remove-Item $fileLog -ErrorAction SilentlyContinue
Composer
[In]::Type('files fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
$end = (Get-Date).AddSeconds(75)
while ((Get-Date) -lt $end -and -not (Test-Path $fileLog)) { if (Hit 'pill' 'Allow' 1 $script:pressed) { Press 'pill' 'Allow' $script:pressed | Out-Null } }
Shot '07b4-files'
$results.Add("INFO files: $(Get-Content $fileLog -Raw -ErrorAction SilentlyContinue)")
$there = @(Get-ChildItem $names | ForEach-Object Name | Sort-Object)
$results.Add("INFO folder holds: $($there -join ', ')")
Check (($there -contains 'renamed.txt') -and ($there -notcontains 'a.txt') -and ($there -notcontains 'renamed.txt.txt')) 'a file is renamed, with its hidden ending kept right'
Check ((Body (Join-Path $names 'b.txt')) -eq 'b.txt' -and (Body (Join-Path $names 'renamed.txt')) -eq 'a.txt') 'a rename never goes over another file'
Check (($there -contains 'New') -and ($there -notcontains 'Old')) 'a folder is renamed'
Check ($null -ne (Get-Process notepad -ErrorAction SilentlyContinue)) 'a file opens in the app that was named'
Check ($there -notcontains 'ran.txt') 'a file that would run is left alone'
Kill-Notepad

# ------------------------------------------------------------------ search, and a spent allowance
Composer
[In]::Type('look up a quiet walk')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'a searched answer is an answer'
Shot '07c-searched-answer'
Composer
[In]::Type('use up the allowance')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'allowance spent; request kept' 20) 'a spent allowance keeps the request'
Start-Sleep -Milliseconds 500
Shot '07d-allowance-spent'
Check ($null -ne (Hit 'pill' 'Resume' 5)) 'the kept request can be resumed'
Mark
Check (Press 'pill' 'Resume') 'Resume can be pressed'
Check (LogHas 'allowance spent; request kept' 20) 'resuming tries the kept request again'

# ------------------------------------------------------------------ Stop and pause
Composer
[In]::Type('count slowly')
Mark
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 1
Shot '08-working-dark'
$sizes = foreach ($i in 0..11) { $s = Pill; "$($s.width)x$($s.height) $($s.title)"; Start-Sleep -Milliseconds 250 }
$results.Add("INFO working pill: $(($sizes | Select-Object -Unique) -join ', ')")
Check (@($sizes | Select-Object -Unique).Count -eq 1 -and $sizes[0] -match 'x48 Working') 'the working pill keeps one shape and says only that it is working'
$grip = Hit 'pill' 'Composer' 2
if ($grip) { [In]::Drag($grip.x,$grip.y,-145,174) }
$moved = Hit 'pill' 'Composer' 2
Check ($grip -and $moved -and ($moved.y - $grip.y) -gt 160 -and ($grip.x - $moved.x) -gt 130) 'the working pill follows a diagonal drag'
Shot '08b-moved'
if ($moved) { [In]::Drag($moved.x,$moved.y,90,(38-$moved.y)) }
$docked = Hit 'pill' 'Composer' 2
Check ($docked -and $docked.y -lt 36 -and $docked.y -gt 18) 'letting go near the top docks the pill'
Shot '08c-docked'
Check (Press 'pill' 'Composer') 'one click on the working pill opens typing'
$s = Pill
Check ($s.typing -and $s.title -match 'Working' -and [In]::Front() -eq 'Flick pill') 'the typing row opens under the task'
Shot '08d-typing-while-working'
Check (Press 'pill' 'Close') 'close the typing row'
$s = Pill
Check ($s.visible -and -not $s.typing -and $s.title -match 'Working') 'closing the row leaves the task and its pill'
Mark
$pause = Hit 'pill' 'Pause' 3
if ($pause) { [In]::Drift($pause.x,$pause.y,6,3) }
Check (LogHas 'task finished: stopped' 15) 'Pause works first time, even when the hand moves'
Start-Sleep -Milliseconds 500
$s = Pill
Check ($s.title -eq 'Paused' -and $null -ne (Hit 'pill' 'Resume' 2)) 'the pill says it is paused'
$after = Hit 'pill' 'Composer' 2
Check ($after -and $docked -and [Math]::Abs($after.y - $docked.y) -lt 3) 'pressing a button never moves the pill'
Shot '09-paused-dark'
Check (Press 'pill' 'Composer') 'type directly in the paused pill'
Shot '09b-inline'
Check (Press 'pill' 'Close') 'collapse the typing row without submitting'

# Words typed before the task can take them are kept and used.
Composer
[In]::Type('count slowly')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 1
Mark
Check (Press 'pill' 'Stop') 'Stop can be pressed'
Check (LogHas 'task finished: stopped' 15) 'Stop works first time'
Start-Sleep -Milliseconds 400
$s = Pill
Check ($s.visible -and $s.title -eq 'Stopped') 'the pill stays after Stop'

# ------------------------------------------------------------------ several Flicks in a row
Composer
[In]::Type('count slowly')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Milliseconds 900
$h = Hit 'pill' 'Composer' 2
if ($h) { [In]::Move($h.x, $h.y) }
Check ($null -ne (Hit 'row' 'NewFlick' 4)) 'the + shows beside a working pill'
Shot '30-plus-dark'
Check (Press 'row' 'NewFlick') 'a new Flick can be added while one works'
Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.flicks -eq 2 -and $s.place -eq 2 -and $s.typing -and [In]::Front() -eq 'Flick pill') 'the new one is open and ready to type in'
Check ($null -ne (Hit 'row' 'StopFlick(0)' 3)) 'the first one waits beside it, still working'
Shot '31-two-dark'
Mark
[In]::Type('what is two and two')
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'the second answers while the first works'
Shot '32-two-answered-dark'
Check (Press 'row' 'Turn(0)') 'a click on the waiting one opens it'
Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.place -eq 1 -and $s.title -match 'Working') 'it is as it was left, still working'
Check ($null -ne (Hit 'row' 'CloseFlick(1)' 3)) 'the other waits on its other side'
Shot '33-turned-dark'
Mark
Check (Press 'pill' 'Stop') 'the first can be stopped'
Check (LogHas 'task finished: stopped' 15) 'and only that one stops'
Composer
[In]::Chord([uint16[]]@(0x11, 0x32)); Start-Sleep -Milliseconds 700
$s = Pill
Check ($s.place -eq 2 -and $s.words -match 'two and two') 'Ctrl+2 goes to the second, with its reply'
Composer
[In]::Type('new flick')
[In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
Check ((Pill).flicks -eq 3 -and (Pill).draft -eq '') 'the words for it add a third, and are not sent'
Shot '34-three-dark'
[In]::Chord([uint16[]]@(0x11, 0x57)); Start-Sleep -Milliseconds 900
Check ((Pill).flicks -eq 2) 'Ctrl+W closes the open one'
Check ((Press 'row' 'CloseFlick(0)') -and (Pill).flicks -eq 1) 'the × on a waiting one closes it'
Start-Sleep -Milliseconds 500
Shot '35-one-again-dark'
Check (@(Get-Process Flick).Count -le 2) 'a closed Flick leaves nothing running'

# ------------------------------------------------------------------ numbered notes
$panel = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'controls.ps1'), '-Log', $heard -PassThru
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not [In]::Shown('Flick Controls')) { Start-Sleep -Milliseconds 250 }
Start-Sleep -Seconds 1
foreach ($look in 'dark', 'light') {
    # Dark: every note always says its words, and only a click opens one. Light: that is switched off, so there are only numbers and pointing opens one.
    if ($look -eq 'light') { Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500; Set-Setting 'note_words' $false; $flick = Start-Flick ($base + @{ FLICK_THEME = 'light' }) }
    Composer
    [In]::Type('notes fixture, explain the controls')
    Mark
    [In]::Chord([uint16[]]@(0x0D))
    if (Hit 'pill' 'Allow' 5) { Press 'pill' 'Allow' | Out-Null }
    Check (LogHas 'task finished' 20) "the things in a window are numbered ($look)"
    $one = Hit 'notes' 'Note(1)' 5
    Check ($one -and (Hit 'notes' 'Note(3)' 2)) "three numbers are on screen ($look)"
    [In]::Move(10, 700)
    Shot "36-notes-$look"
    if ($one) { [In]::Move($one.x, $one.y); Start-Sleep -Milliseconds 400 }
    if ($look -eq 'dark') { Check ((Pill).note -ne 1) "pointing at a note with words changes nothing ($look)" }
    else { Check ((Pill).note -eq 1) "pointing at a number opens it ($look)" }
    Shot "37-note-hover-$look"
    if ($one) { [In]::Click($one.x, $one.y); Start-Sleep -Milliseconds 300; [In]::Move(10, 700); Start-Sleep -Milliseconds 500 }
    Check ((Pill).note -eq 1) "a click keeps it open ($look)"
    Shot "38-note-open-$look"
    Composer
    [In]::Type('next note')
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 500
    Check ((Pill).note -eq 2) "the words go to the next one ($look)"
    $one = Hit 'notes' 'Note(1)' 2
    [In]::Shift('Flick Controls', 140, 60); Start-Sleep -Milliseconds 1200
    $moved = Hit 'notes' 'Note(1)' 2
    $results.Add("INFO the note went from $($one.x),$($one.y) to $($moved.x),$($moved.y)")
    Check ($one -and $moved -and [Math]::Abs($moved.x - $one.x - 140) -lt 6 -and [Math]::Abs($moved.y - $one.y - 60) -lt 6) "the notes stay on their things when the window moves ($look)"
    Shot "39-notes-moved-$look"
    [In]::Shift('Flick Controls', -140, -60)
    if ($look -eq 'dark') {
        $over = Start-Process notepad -WindowStyle Maximized -PassThru
        $tag = Hit 'notes' 'Tag' 10
        Check ([bool]$tag) 'with another window over them the notes wait as one tag'
        Shot '40-notes-behind-dark'
        if ($tag) { [In]::Click($tag.x, $tag.y) }
        Check ([bool](Hit 'notes' 'Note(1)' 5)) 'a click on the tag brings their window and the notes back'
        [In]::Move(10, 700)
        Shot '41-notes-back-dark'
        Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
    }
    Composer
    [In]::Type('clear the numbers')
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 500
    Check (@((Pill).notes).Count -eq 0) "and they can be cleared ($look)"
}

# ------------------------------------------------------------------ files, waiting, closing, and ending at once
Remove-Item (Join-Path $env:TEMP 'flick-filing.log') -Force -ErrorAction SilentlyContinue
Start-Process notepad; Start-Sleep -Seconds 2
Composer
[In]::Type('filing fixture')
Mark
[In]::Chord([uint16[]]@(0x0D))
$end = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $end -and (LogLacks 'task finished')) { if (Hit 'pill' 'Allow' 1) { Press 'pill' 'Allow' | Out-Null } }
$filing = Get-Content (Join-Path $env:TEMP 'flick-filing.log') -Raw -ErrorAction SilentlyContinue
$results.Add("INFO filing:`n$filing")
$docs = [Environment]::GetFolderPath('MyDocuments'); $desk = [Environment]::GetFolderPath('Desktop')
Check ((Test-Path "$docs\Flick test\list.txt") -and (Get-Content "$docs\Flick test\list.txt") -eq 'milk') 'a folder and a text file are made in Documents'
Check ((Test-Path "$desk\Flick test.zip") -and (Test-Path "$desk\Flick test\LIST two.txt")) 'it is zipped, unzipped and renamed on the Desktop'
Check ($filing -match 'already has list.txt, so nothing was done') 'nothing that is there is replaced'
Check ($filing -match 'Only files in Desktop, Documents and Downloads') 'a file elsewhere is refused'
Check ($filing -match 'No change for 2 s') 'it can wait for a window to come to rest'
Check ($filing -match '(?i)notepad has closed|notepad is still open') 'an app is closed, or says why not'
Remove-Item "$docs\Flick test", "$desk\Flick test", "$desk\Flick test.zip" -Recurse -Force -ErrorAction SilentlyContinue
Composer
[In]::Type('quick fixture in the controls')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: verified' 10) 'a step that shows it worked ends the request'
Start-Sleep -Milliseconds 500
Check ((Pill).words -eq 'Done.') "without waiting for the model, it says '$((Pill).words)'"
Composer
[In]::Type('have another flick count')
[In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Seconds 3
Check ((Pill).flicks -eq 2) 'another Flick starts for a task of its own'
Shot '42-another-flick'

Stop-Process -Id $panel.Id -Force -ErrorAction SilentlyContinue
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500; Set-Setting 'note_words' $true
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ the pill as a drop
$script:drop = $true
foreach ($look in 'dark', 'light') {
    [In]::Move(10, 700)
    $flick = Start-Flick ($base + @{ FLICK_THEME = $look })
    Start-Sleep -Seconds 1
    Check ((Pill).width -le 60) "with nothing going on the pill is a drop ($look), $((Pill).width) wide"
    Shot "50-drop-$look"
    $h = Hit 'pill' 'Composer' 3
    if ($h) { [In]::Move($h.x, $h.y); Start-Sleep -Milliseconds 700 }
    Check ((Pill).width -gt 300) "pointing at it opens the whole pill ($look)"
    Shot "51-drop-open-$look"
    [In]::Move(10, 700); Start-Sleep -Milliseconds 700
    Check ((Pill).width -le 60) "and it closes again when you leave ($look)"
    if ($look -eq 'light') {
        $h = Hit 'pill' 'Composer' 3
        [In]::Move($h.x, $h.y); Start-Sleep -Milliseconds 600
        $h = Hit 'pill' 'Composer' 3
        [In]::Drag($h.x, $h.y, -900, 0); Start-Sleep -Milliseconds 500
        [In]::Move(10, 700); Start-Sleep -Milliseconds 900
        $h = Hit 'pill' 'Composer' 3
        Check ($h.x -lt 60) "in the left corner the drop stays in the corner, at $($h.x)"
        Shot '54-drop-left-light'
    }
    Composer
    Check ((Pill).width -gt 300) "the shortcut opens it to type ($look)"
    [In]::Type('slowly count')
    Mark
    [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Milliseconds 900
    $small = (Pill).width; $phase = Phase
    $results.Add("INFO while working ($look): $small wide, $phase")
    Shot "52-drop-working-$look"
    Check ($small -le 60) "work goes on in the drop ($look)"
    Check (LogHas 'task finished' 30) "the task ends ($look)"
    Start-Sleep -Milliseconds 700
    $results.Add("INFO its answer ($look): $((Pill).words) at $((Pill).width) wide")
    Check ((Pill).width -gt 120 -and (Pill).width -lt 400) "a short answer opens a bubble that fits it ($look)"
    Shot "53-drop-answer-$look"
    $end = (Get-Date).AddSeconds(25)
    while ((Get-Date) -lt $end -and (Pill).width -gt 60) { [In]::Move(10 + (Get-Random 5), 700); [In]::Nudge(); Start-Sleep -Milliseconds 400 }
    Check ((Pill).width -le 60 -and (Pill).words) "then it is a drop again and keeps the answer ($look)"
}
$script:drop = $false
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })

# ------------------------------------------------------------------ idle
Start-Sleep -Seconds 6
$f = Get-Process -Id $flick.Id
$cpu0 = $f.TotalProcessorTime.TotalMilliseconds
Start-Sleep -Seconds 20
$f.Refresh()
$cpu = $f.TotalProcessorTime.TotalMilliseconds - $cpu0
$mem = [math]::Round($f.WorkingSet64 / 1MB, 1)
$results.Add("INFO idle CPU over 20 s: $([math]::Round($cpu)) ms; working set $mem MB")
Check ($cpu -lt 400) 'close to no CPU at rest'

# ------------------------------------------------------------------ call, dark
# The microphone is replaced by a scripted transcript (FLICK_TEST_TRANSCRIPT). The phrase in
# FLICK_TEST_LATE arrives after hang-up, as a slow transcript from the service would.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'what can you do'; FLICK_TEST_LATE = 'open notepad' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Start-Sleep -Milliseconds 900
Shot '10-call-hearing-dark'
Check (LogHas 'speech: request' 20) 'a spoken phrase becomes a request'
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered'
Start-Sleep -Milliseconds 600
Shot '11-call-reply-dark'
Mark
Check (Press 'pill' 'EndCall') 'End call can be pressed'
Check (LogHas 'call ended' 5) 'the call ends'
Check (LogHas 'speech ignored: stale session' 10) 'a transcript arriving after hang-up is dropped'
Start-Sleep -Seconds 2
Check ((LogLacks 'speech: request') -and (LogLacks 'approval asked')) 'the late transcript starts nothing'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'the late "open notepad" opened nothing'
Shot '12-call-ended-dark'

# Half a sentence waits for the rest. Words said to someone else end without a reply.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'look up the|quiet walk near here|I was talking to someone else|yeah ben'; FLICK_TEST_GAP = '3000' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'speech: unfinished' 20) 'half a sentence waits'
Check (LogHas 'task finished: answer' 20) 'the rest of the sentence completes the request'
Check (LogHas 'speech ignored' 20) 'an aside is not a request'
Check (LogHas 'task finished: ignored' 20) 'words for someone else end quietly'
Start-Sleep -Milliseconds 500
Shot '12b-ignored-dark'
Press 'pill' 'EndCall' | Out-Null

# A spoken "allow" that arrives after hang-up must not approve the waiting step.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'send it'; FLICK_TEST_LATE = 'allow' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'approval asked: confirm=true' 25) 'a spoken send waits for approval'
# Press End call from a frame that already shows the approval row.
Check ($null -ne (Hit 'pill' 'Allow' 5)) 'the approval row shows during the call'
Start-Sleep -Milliseconds 700
Mark
Check (Press 'pill' 'EndCall' (Get-Date).AddSeconds(-0.5)) 'End call can be pressed while a step waits'
Check (LogHas 'call ended' 5) 'the call ends while the step still waits'
Check (LogHas 'speech ignored: stale session' 10) 'a late "allow" is dropped'
Start-Sleep -Seconds 2
Check (LogLacks 'approval answered') 'a late "allow" approves nothing'
Mark
Press 'pill' 'Deny' | Out-Null
Check (LogHas 'task finished: blocked' 20) 'the waiting step still needs a person and Deny ends it'

# Muted, with "Unmute by voice" on: only "unmute" gets through.
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'mute|open notepad|allow|unmute|what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'call muted' 20) 'saying "mute" mutes'
Start-Sleep -Milliseconds 300
Shot '20-call-muted-dark'
Check (LogHas 'call unmuted' 30) 'saying "unmute" unmutes'
Check ((LogCount 'speech ignored: muted') -ge 2) 'phrases while muted are ignored'
Check (LogHas 'task finished: answer' 25) 'after unmuting, a question is answered'
Check (((LogCount 'speech: request') -eq 1) -and (LogLacks 'approval asked')) 'nothing said while muted ran'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'the muted "open notepad" opened nothing'
Press 'pill' 'EndCall' | Out-Null

# Muted, with "Unmute by voice" off: the microphone is let go until Unmute is pressed.
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'voice_unmute' $false
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'mute|open notepad|unmute'; FLICK_TEST_TRANSCRIPT_RESUME = 'what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'recognition suspended' 20) 'muting without voice unmute stops listening'
Mark
Start-Sleep -Seconds 8
Check ((LogLacks 'speech ignored') -and (LogLacks 'speech: ')) 'nothing is heard while listening is off'
Mark
Check (Press 'pill' 'Mute') 'Unmute can be pressed'
Check (LogHas 'recognition resumed' 5) 'unmuting starts listening again'
Check (LogHas 'task finished: answer' 25) 'speech after unmuting works'
Check ($null -eq (Get-Process notepad -ErrorAction SilentlyContinue)) 'nothing from the muted time ran'
Press 'pill' 'EndCall' | Out-Null
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Set-Setting 'voice_unmute' $true

# The recognition session ends by itself mid-call and comes back.
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = '!drop|what can you do'; FLICK_TEST_GAP = '2500' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Check (LogHas 'recognition interrupted; restarting' 20) 'a dropped recognition session is noticed'
Check (LogHas 'task finished: answer' 25) 'the call keeps working after the session comes back'
Check (-not (LogLacks 'speech: request')) 'the phrase after the drop is heard'
Press 'pill' 'EndCall' | Out-Null

# ------------------------------------------------------------------ light theme
Set-Setting 'welcomed' $false
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
Shot '12b-welcome-light'
Check (Press 'settings' 'SetupDone') 'finish light setup'
Check (Focus-Composer) 'focus after light setup'
[In]::Type('What is on my screen?')
Shot '13-typing-light'
# An earlier step docked the pill, so home is wherever the first double-click puts it.
$docked = Hit 'pill' 'Grip' 2
if ($docked) { [In]::Click($docked.x,$docked.y); [In]::Click($docked.x,$docked.y); Start-Sleep -Milliseconds 700 }
$grip = Hit 'pill' 'Grip' 2
if ($grip) { [In]::Drag($grip.x,$grip.y,-120,300) }
$low = Hit 'pill' 'Grip' 2
Check ($grip -and $low -and [Math]::Abs($low.y-$grip.y-300) -lt 8) 'the grip moves the pill at rest'
Shot '13a-pill-moved'
if ($low) { [In]::Click($low.x,$low.y); [In]::Click($low.x,$low.y); Start-Sleep -Milliseconds 700 }
$home2 = Hit 'pill' 'Grip' 2
Check ($grip -and $home2 -and [Math]::Abs($home2.x-$grip.x) -lt 6 -and [Math]::Abs($home2.y-$grip.y) -lt 12) 'a double-click puts it back'
Check (Settings-Box) 'open light settings'
Shot '13b-settings-light'
Check (Press 'settings' 'Page(2)') 'open light voice preferences'
Shot '13c-voice-light'
Check (Press 'settings' 'Page(3)') 'open light agent preferences'
Shot '13d-agent-light'
Check (Press 'settings' 'Page(4)') 'open light memory'
Shot '13e-memory-light'
Check (Press 'settings' 'Back') 'close light settings'
Check ((Pill).draft -eq 'What is on my screen?') 'the draft is intact'
Composer
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'typed question answered in light theme'
Start-Sleep -Milliseconds 600
Shot '14-answered-light'
Composer
Start-Sleep -Milliseconds 400
Shot '15-follow-up-light'
[In]::Type('send it')
Mark
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true' 20) 'Send asks in light theme too'
Start-Sleep -Milliseconds 600
Shot '16-send-approval-light'
Press 'pill' 'Deny' | Out-Null
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light'; FLICK_TEST_TRANSCRIPT = 'what can you do' })
[In]::Chord([uint16[]]@(0x1B))
Mark
CallKey
Start-Sleep -Milliseconds 900
Shot '17-call-hearing-light'
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered in light theme'
Start-Sleep -Milliseconds 600
Shot '18-call-reply-light'
Press 'pill' 'EndCall' | Out-Null

# Inspect the actual host backdrop separately from the Windows Server fallback.
foreach ($appearance in 'light','dark') {
    $flick = Start-Flick ($base + @{ FLICK_THEME = $appearance; FLICK_GLASS = '1' })
    [In]::Chord([uint16[]]@(0x1B))
    Composer
    Shot "21-input-$appearance"
    Check (Settings-Box) "open $appearance settings over host backdrop"
    [In]::Move(10,10)
    Shot "22-settings-$appearance"
}
# ------------------------------------------------------------------ reduced motion
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_REDUCED_MOTION = '1' })
[In]::Chord([uint16[]]@(0x1B))
Composer
Shot '19-reduced-motion-dark'
[In]::Chord([uint16[]]@(0x1B))

# ------------------------------------------------------------------ Nook link (test pipe)
$pipe = '\\.\pipe\Flick.Nook.ci'
$flick = Start-Flick ($base + @{ FLICK_NOOK_PIPE = $pipe }) @('--nook-test')
$probeOut = Join-Path $Out 'nook-probe.txt'
$env:FLICK_NOOK_PIPE = $pipe
$probe = Start-Process -FilePath $installed -ArgumentList '--nook-probe', '--portable' -PassThru -RedirectStandardOutput $probeOut
if (-not $probe.WaitForExit(30000)) { $probe.Kill() }
Remove-Item Env:FLICK_NOOK_PIPE
$said = Get-Content $probeOut -Raw
Check ($probe.ExitCode -eq 0) 'Nook client gets the hello and a full state'
Check ($said -match '"accessKey"' -and $said -match '"canSubmit"') 'Nook state carries every field'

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

# Flick was opened, updated and closed many times by now. Windows writes a report for each one that ends badly,
# also when nobody would have noticed.
$version = (Select-String -Path "$PSScriptRoot/../Cargo.toml" -Pattern '^version = "(.+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
Start-Sleep -Seconds 3
$crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000, 1002; StartTime = (Get-Date).AddHours(-1) } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'Flick' -and $_.Message -match [regex]::Escape($version) })
Check ($crashes.Count -eq 0) "Windows recorded no crash or hang of Flick $version"
$crashes | Select-Object -First 5 | ForEach-Object { $results.Add('INFO ' + ($_.Message -replace '\s+', ' ')) }

$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

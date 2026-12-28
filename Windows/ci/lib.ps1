# What drive.ps1 and setup.ps1 share: real input, pictures, checks, and a desktop with nothing in the way.
# Dot-sourced, with $Exe and $Out set.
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
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int how);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    // Flick's window: gone, down on the taskbar, or open.
    public static string Home() { var h = FindWindow("Flick.Window", null); return h == IntPtr.Zero || !IsWindowVisible(h) ? "gone" : IsIconic(h) ? "down" : "open"; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int l, t, r, b; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static int HomeTall() { RECT r; var h = FindWindow("Flick.Window", null); return h != IntPtr.Zero && GetWindowRect(h, out r) ? r.b - r.t : 0; }
    public static void HomeDown() { var h = FindWindow("Flick.Window", null); if (h != IntPtr.Zero) ShowWindow(h, 7); }
    public static void HomeSize(int w, int t) { SetWindowPos(FindWindow("Flick.Window", null), IntPtr.Zero, 40, 40, w, t, 0x14); }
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
        if (pid != AppPid || (Front() != "Flick pill" && Front() != "Flick") || h != GetForegroundWindow())
            throw new InvalidOperationException("Stopped test input because Flick lost focus to '" + Front() + "' (process " + pid + ").");
    }
    public static void Chord(ushort[] keys) {
        if (keys.Length == 1 && keys[0] == 0x0D) RequirePill();
        var l = new System.Collections.Generic.List<INPUT>();
        foreach (var k in keys) l.Add(Key(k, false, k == 0x27 || k == 0x25));
        for (int j = keys.Length - 1; j >= 0; j--) l.Add(Key(keys[j], true, keys[j] == 0x27 || keys[j] == 0x25));
        SendInput((uint)l.Count, l.ToArray(), Marshal.SizeOf(typeof(INPUT)));
    }
    // A key for the setup window, and only for it.
    public static void Setup(ushort key) {
        if (Front() != "Flick settings") throw new InvalidOperationException("Setup isn't in front: '" + Front() + "'");
        SendInput(2, new[] { Key(key, false, false), Key(key, true, false) }, Marshal.SizeOf(typeof(INPUT)));
        System.Threading.Thread.Sleep(250);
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
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
    public static void Shift(string title, int dx, int dy) { RECT r; var h = FindWindow(null, title); if (GetWindowRect(h, out r)) SetWindowPos(h, IntPtr.Zero, r.L + dx, r.T + dy, 0, 0, 0x15); }
    public static bool Shown(string title) { return FindWindow(null, title) != IntPtr.Zero; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static bool Apart(string a, string b, int edge) { RECT p, q; if (!GetWindowRect(FindWindow(null, a), out p) || !GetWindowRect(FindWindow(null, b), out q)) return false; return p.R - edge <= q.L + edge || q.R - edge <= p.L + edge || p.B - edge <= q.T + edge || q.B - edge <= p.T + edge; }
    [StructLayout(LayoutKind.Sequential)] struct GUI { public int cb; public uint flags; public IntPtr active, focus, capture, menu, move, caret; public int l, t, r, b; }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint t, ref GUI g);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    public static long FocusedWindow() { var g = new GUI(); g.cb = Marshal.SizeOf(g); return GetGUIThreadInfo(0, ref g) ? g.focus.ToInt64() : 0; }
    // The kind of control that has the keyboard.
    public static string Focus() { var g = new GUI(); g.cb = Marshal.SizeOf(g); GetGUIThreadInfo(0, ref g); var s = new System.Text.StringBuilder(64); GetClassName(g.focus, s, 64); return s.ToString(); }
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
# A Flick these checks didn't start would take the pill and the log from the one they did. Say where it came from.
function Strays([int]$ours) {
    foreach ($f in Get-CimInstance Win32_Process -Filter "Name = 'Flick.exe'") {
        if ($f.ProcessId -eq $ours -or $f.ParentProcessId -eq $ours) { continue }
        $from = Get-Process -Id $f.ParentProcessId -ErrorAction SilentlyContinue
        $script:results.Add("INFO another Flick ($($f.ProcessId)), started $($f.CreationDate.ToString('HH:mm:ss')) by $($from.ProcessName) ($($f.ParentProcessId)): $($f.CommandLine)")
        Stop-Process -Id $f.ProcessId -Force -ErrorAction SilentlyContinue
    }
}
# Windows' three switches for the microphone. The first is for the whole PC.
$consent = 'SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone'
function Set-Microphone([string]$device, [string]$apps, [string]$desktop) {
    foreach ($set in @("HKLM:\$consent", $device), @("HKCU:\$consent", $apps), @("HKCU:\$consent\NonPackaged", $desktop)) {
        if (-not (Test-Path $set[0])) { New-Item -Path $set[0] -Force | Out-Null }
        Set-ItemProperty -Path $set[0] -Name Value -Value $set[1]
    }
}
function Start-Flick([hashtable]$envs, [string[]]$extra = @()) {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    # A busy PC can take seconds to clear a stopped program away, and until then the next one would hand over to it.
    for ($i = 0; $i -lt 50 -and (Get-Process Flick -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
    # Each run starts with no remembered sends or deletes, so its prompts are its own.
    if (Test-Path $settingsFile) {
        $j = Get-Content $settingsFile -Raw | ConvertFrom-Json
        if ($j.approved) {
            $j.approved = @($j.approved | Where-Object { -not $_.StartsWith('allow|') })
            [System.IO.File]::WriteAllText($settingsFile, ($j | ConvertTo-Json -Depth 6))
        }
    }
    if (Test-Path $hits) { Remove-Item $hits -Force }
    Mark
    foreach ($k in $envs.Keys) { Set-Item -Path "Env:$k" -Value $envs[$k] }
    [In]::CloseStray() | Out-Null
    Strays 0
    # Windows PowerShell 5.1 refuses an empty ArgumentList.
    $p = if ($extra.Count) { Start-Process -FilePath $installed -ArgumentList $extra -PassThru }
         else { Start-Process -FilePath $installed -PassThru }
    [In]::AppPid = $p.Id
    foreach ($k in $envs.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
    Strays $p.Id
    # Its window goes down to the taskbar, so these checks use the pill. window.ps1 is about the window.
    if (-not $script:inWindow) { [In]::HomeDown(); Start-Sleep -Milliseconds 500 }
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
# After setting up, the window is there with the keyboard in it. It then goes down, so the checks after it use the pill.
function Window-Ready() {
    for ($i = 0; $i -lt 25 -and -not ([In]::Front() -eq 'Flick' -and (Pill).front); $i++) { Start-Sleep -Milliseconds 200 }
    return ([In]::Home() -eq 'open' -and [In]::Front() -eq 'Flick' -and $null -ne (Hit 'home' 'Field' 2))
}
function To-Pill() { [In]::HomeDown(); Start-Sleep -Milliseconds 700; Composer }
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
    # A slow runner can still be busy with the last thing.
    for ($i = 0; $i -lt 3; $i++) {
        Set-Clipboard -Value 'nothing was copied'
        [In]::Chord([uint16[]]@(0x11, 0x41)); Start-Sleep -Milliseconds 200
        [In]::Chord([uint16[]]@(0x11, 0x43)); Start-Sleep -Milliseconds (400 + 600 * $i)
        $got = [string](Get-Clipboard -Raw)
        if ($got -ne 'nothing was copied') { return $got }
    }
    # Some runners copy nothing at all. Then the document is asked itself, and the log says where the keyboard was.
    $results.Add("INFO nothing was copied: front '$([In]::Front())', keyboard in '$([In]::Focus())'")
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $h = (Get-Process notepad | Where-Object MainWindowHandle | Select-Object -First 1).MainWindowHandle
    $kinds = [System.Windows.Automation.ControlType]::Document, [System.Windows.Automation.ControlType]::Edit
    foreach ($k in $kinds) {
        $of = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $k)
        $e = [System.Windows.Automation.AutomationElement]::FromHandle($h).FindFirst('Descendants', $of)
        if ($e) { return $e.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1) }
    }
    return $got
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
$results.Add("INFO microphone switches at start: " + (("HKLM:\$consent", "HKCU:\$consent", "HKCU:\$consent\NonPackaged" | ForEach-Object { [string](Get-ItemProperty $_ -ErrorAction SilentlyContinue).Value }) -join ', '))
Set-Microphone Allow Allow Allow

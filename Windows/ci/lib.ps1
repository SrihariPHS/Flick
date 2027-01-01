# What every check of the real app shares: real input, pictures, results, and a desktop with nothing in the way.
# Dot-sourced, with $Exe and $Out set. The provider is Flick's fake agent unless a check says otherwise: nothing
# signs in, sends a message or changes anything outside the runner.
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
    public static void TalkKey(bool down) {
        var keys = down ? new[] { Key(0x11, false, false), Key(0x12, false, false), Key(0xBE, false, false) }
                        : new[] { Key(0xBE, true, false), Key(0x12, true, false), Key(0x11, true, false) };
        SendInput(3, keys, Marshal.SizeOf(typeof(INPUT)));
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
    // A person typing somewhere else, at a person's pace. Whatever has the keyboard gets it.
    // Real keys, as a keyboard sends them: the new Notepad mixes up letters that come without one when it is slow.
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern short VkKeyScan(char c);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint how);
    public static void Hands(string s, int pause) {
        foreach (char c in s) {
            short k = VkKeyScan(c);
            var a = Key((ushort)(k & 0xFF), false, false); a.u.k.wScan = (ushort)MapVirtualKey((uint)(k & 0xFF), 0);
            var b = a; b.u.k.dwFlags = 2;
            var keys = (k & 0x100) != 0 ? new[] { Key(0x10, false, false), a, b, Key(0x10, true, false) } : new[] { a, b };
            // A finger stays on its key for a moment. The new Notepad loses letters that are let go of at once.
            SendInput((uint)keys.Length - 1, keys, Marshal.SizeOf(typeof(INPUT))); System.Threading.Thread.Sleep(25);
            SendInput(1, new[] { keys[keys.Length - 1] }, Marshal.SizeOf(typeof(INPUT)));
            System.Threading.Thread.Sleep(pause);
        }
    }
    // Starts to type in the very moment another window takes the front.
    public static bool Meets(string title, string s, int pause) {
        for (var clock = System.Diagnostics.Stopwatch.StartNew(); clock.ElapsedMilliseconds < 20000; System.Threading.Thread.Sleep(1))
            if (Front() == title) { Hands(s, pause); return true; }
        return false;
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
    // One key held down, so it repeats, or let go.
    public static void Hold(ushort key, int times) { for (int i = 0; i < times; i++) { SendInput(1, new[] { Key(key, false, false) }, Marshal.SizeOf(typeof(INPUT))); System.Threading.Thread.Sleep(40); } SendInput(1, new[] { Key(key, true, false) }, Marshal.SizeOf(typeof(INPUT))); }
    // Windows counts only real input as someone being there.
    public static void Nudge() { var i = new INPUT(); i.u.m.dwFlags = 1; i.u.m.dx = 1; SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT))); }
    // Clicks into a window as a person does, in the middle of what shows of it at its lower right.
    public static void Pick(IntPtr h) { RECT r; if (GetWindowRect(h, out r)) Click(r.R - 60, r.B - 60); }
    delegate bool Each(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(Each f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, Each f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode)] static extern IntPtr Ask(IntPtr h, uint m, IntPtr w, System.Text.StringBuilder l, uint flags, uint ms, out IntPtr r);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    // The newest visible Notepad window, and what stands on the page it shows, asked of the page itself.
    public static IntPtr Notepad() { IntPtr found = IntPtr.Zero; EnumWindows((h, l) => { var c = new System.Text.StringBuilder(64); GetClassName(h, c, 64); if (c.ToString() == "Notepad" && IsWindowVisible(h)) { found = h; return false; } return true; }, IntPtr.Zero); return found; }
    public static IntPtr Titled(string title) { return FindWindow(null, title); }
    public static string Page(IntPtr top) {
        string text = null;
        EnumChildWindows(top, (h, l) => { var c = new System.Text.StringBuilder(64); GetClassName(h, c, 64); var n = c.ToString();
            if ((n == "RichEditD2DPT" || n == "Edit" || n.Contains(".EDIT.")) && IsWindowVisible(h)) { var s = new System.Text.StringBuilder(65536); IntPtr r; if (Ask(h, 0xD, (IntPtr)65536, s, 2, 3000, out r) != IntPtr.Zero) { text = s.ToString(); return false; } } return true; }, IntPtr.Zero);
        return text;
    }
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
    public static void Shift(string title, int dx, int dy) { RECT r; var h = FindWindow(null, title); if (GetWindowRect(h, out r)) SetWindowPos(h, IntPtr.Zero, r.L + dx, r.T + dy, 0, 0, 0x15); }
    public static bool Shown(string title) { return FindWindow(null, title) != IntPtr.Zero; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static bool Apart(string a, string b, int edge) { RECT p, q; if (!GetWindowRect(FindWindow(null, a), out p) || !GetWindowRect(FindWindow(null, b), out q)) return false; return p.R - edge <= q.L + edge || q.R - edge <= p.L + edge || p.B - edge <= q.T + edge || q.B - edge <= p.T + edge; }
    // Writes down which window has the front, and when that changes, while a person's part is played.
    static System.Collections.Generic.List<string> fronts; static volatile bool following;
    public static void Follow() {
        fronts = new System.Collections.Generic.List<string>(); following = true; var clock = System.Diagnostics.Stopwatch.StartNew();
        new System.Threading.Thread(() => { IntPtr last = new IntPtr(-1);
            while (following) {
                var h = GetForegroundWindow();
                if (h != last) { last = h; var s = new System.Text.StringBuilder(256); GetWindowText(h, s, 256); lock (fronts) fronts.Add(DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0 + " (" + clock.ElapsedMilliseconds + " ms) " + (h == IntPtr.Zero ? "none" : s.ToString())); }
                System.Threading.Thread.Sleep(4);
            } }) { IsBackground = true }.Start();
    }
    public static string Followed() { following = false; lock (fronts) return string.Join(" > ", fronts); }
    public static string Front() { var s = new System.Text.StringBuilder(256); GetWindowText(GetForegroundWindow(), s, 256); return s.ToString().StartsWith("Flick pill · ") ? "Flick pill" : s.ToString(); }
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
# What this PC could not show. It is counted at the end, so nobody takes it for a pass.
$skipped = 0
function Skip([string]$what) { $results.Add("SKIP $what"); $script:skipped++; Write-Host "SKIP $what" }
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
    # Reveal secondary controls as a person would, without clicking the primary button.
    if ($surface -eq 'pill' -and $act -in 'Close','Always','Pause','MoveBehind','Mute','TypeMessage','Fold','Add','EndCall') {
        $state = Pill
        if ($state.visible -and $act -notin $state.pill.act) {
            [In]::Move(($state.box[0] + 20), ($state.box[3] - 16))
        }
    }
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
# True as soon as it holds. A slow PC gets some seconds for it.
function Soon([scriptblock]$ok, [int]$seconds = 5) {
    for ($i = 0; $i -lt $seconds * 20; $i++) { if (& $ok) { return $true }; Start-Sleep -Milliseconds 50 }
    return $false
}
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
function Start-Flick([hashtable]$envs, [string[]]$extra = @(), [bool]$again = $false) {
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
    if ($p.HasExited -and !$again -and !$extra) {
        # Something else on this PC opened Flick first, without the settings of the check, and ours handed over to it.
        Get-CimInstance Win32_Process -Filter "Name='Flick.exe'" | ForEach-Object {
            $by = Get-CimInstance Win32_Process -Filter "ProcessId=$($_.ParentProcessId)"
            $results.Add("INFO another Flick was here first: $($_.CommandLine), started $($_.CreationDate.ToString('HH:mm:ss.fff')) by $($by.Name) ($($_.ParentProcessId))")
        }
        return Start-Flick $envs $extra $true
    }
    return $p
}
function Set-Setting([string]$name, $value) {
    $j = if (Test-Path $settingsFile) { Get-Content $settingsFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
    $j | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force
    [System.IO.File]::WriteAllText($settingsFile, ($j | ConvertTo-Json -Depth 6))
}
# What the pill says and how big it is, from the last frame it drew.
# It can be empty in the moment it is written.
function Pill() { for ($i = 0; $i -lt 10; $i++) { try { $p = Get-Content $hits -Raw | ConvertFrom-Json; if ($p) { return $p } } catch { }; Start-Sleep -Milliseconds 60 } }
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
# What Windows itself knows of a window: where it is, which part of it shows, and whether it lies on top.
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Under {
    [StructLayout(LayoutKind.Sequential)] public struct R { public int L, T, X, B; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
    [DllImport("user32.dll")] static extern int GetWindowRgnBox(IntPtr h, out R r);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    public static string Told(string title) {
        var h = FindWindow(null, title); R w, g; if (h == IntPtr.Zero || !GetWindowRect(h, out w)) return "no window";
        int kind = GetWindowRgnBox(h, out g);
        return "window " + w.L + "," + w.T + "," + w.X + "," + w.B + ", part " + kind + " " + g.L + "," + g.T + "," + g.X + "," + g.B + ", visible " + IsWindowVisible(h) + ", on top " + ((GetWindowLong(h, -20) & 8) != 0);
    }
}
'@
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

$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$quietNoLaunch = @{ FLICK_NO_LAUNCH = '1' }
# Installed and set up, for the checks that are about something else.
function Install-Flick() {
    $code = Run-Exe $Exe @('--quiet') $quietNoLaunch
    Check ($code -eq 0 -and (Test-Path $installed)) 'Flick installs'
    Set-Setting 'welcomed' $true
    # Windows 11 would put its question about the taskbar over what is clicked here.
    Set-Setting 'taskbar_asked' $true
}
# Windows writes a report for each program that ends badly, also when nobody would have noticed.
function Finish() {
    $version = (Select-String -Path "$PSScriptRoot/../Cargo.toml" -Pattern '^version = "(.+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
    Start-Sleep -Seconds 2
    $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000, 1002; StartTime = (Get-Date).AddHours(-1) } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match 'Flick' -and $_.Message -match [regex]::Escape($version) })
    Check ($crashes.Count -eq 0) "Windows recorded no crash or hang of Flick $version"
    $crashes | Select-Object -First 5 | ForEach-Object { $results.Add('INFO ' + ($_.Message -replace '\s+', ' ')) }
    $results | Set-Content (Join-Path $Out 'results.txt')
    $results | ForEach-Object { Write-Host $_ }
    if ($script:skipped) { Write-Host "$($script:skipped) not checked on this PC" }
    if ($script:failures -gt 0) { Write-Host "$($script:failures) checks failed"; exit 1 }
}

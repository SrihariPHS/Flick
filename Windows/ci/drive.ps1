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
    static INPUT Key(ushort vk, bool up, bool ext) { var i = new INPUT(); i.type = 1; i.u.k.wVk = vk; i.u.k.dwFlags = (up ? 2u : 0u) | (ext ? 1u : 0u); return i; }
    public static void Chord(ushort[] keys) {
        var l = new System.Collections.Generic.List<INPUT>();
        foreach (var k in keys) l.Add(Key(k, false, k == 0x27 || k == 0x25));
        for (int j = keys.Length - 1; j >= 0; j--) l.Add(Key(keys[j], true, keys[j] == 0x27 || keys[j] == 0x25));
        SendInput((uint)l.Count, l.ToArray(), Marshal.SizeOf(typeof(INPUT)));
    }
    public static void Type(string s) {
        foreach (char c in s) {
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
    public static void Move(int x, int y) { SetCursorPos(x, y); }
    public static string Front() { var s = new System.Text.StringBuilder(256); GetWindowText(GetForegroundWindow(), s, 256); return s.ToString(); }
}
'@

function Shot([string]$name) {
    Start-Sleep -Milliseconds 450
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
    Write-Host ($(if ($ok) { 'PASS' } else { 'FAIL' }) + " $what")
}
$local = Join-Path $env:LOCALAPPDATA 'Flick'
$log = Join-Path $local 'flick.log'
$hits = Join-Path $local 'hits.json'
function LogHas([string]$text, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $log) -and ((Get-Content $log -Raw) -match [regex]::Escape($text))) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
function Hit([string]$surface, [string]$act, [int]$seconds = 15) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        if (Test-Path $hits) {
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
function Press([string]$surface, [string]$act) {
    $h = Hit $surface $act
    if ($h) { [In]::Click($h.x, $h.y); Start-Sleep -Milliseconds 400; return $true }
    Write-Host "no $act on $surface"; return $false
}
function Phase() { try { (Get-Content $hits -Raw | ConvertFrom-Json).phase } catch { '' } }
$installed = Join-Path $env:LOCALAPPDATA 'Programs\Flick\Flick.exe'
function Start-Flick([hashtable]$envs, [string[]]$extra = @()) {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    if (Test-Path $hits) { Remove-Item $hits -Force }
    foreach ($k in $envs.Keys) { Set-Item -Path "Env:$k" -Value $envs[$k] }
    $p = Start-Process -FilePath $installed -ArgumentList $extra -PassThru
    foreach ($k in $envs.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
    return $p
}
function Composer() { [In]::Chord([uint16[]]@(0x11, 0x12, 0x27)); Start-Sleep -Milliseconds 700 }
function CallKey() { [In]::Chord([uint16[]]@(0x11, 0x12, 0xBE)); Start-Sleep -Milliseconds 700 }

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
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 1

# ------------------------------------------------------------------ install
$env:FLICK_NO_LAUNCH = '1'
$p = Start-Process -FilePath $Exe -ArgumentList '--quiet' -PassThru -Wait
Remove-Item Env:FLICK_NO_LAUNCH
Check ($p.ExitCode -eq 0) 'installer exits cleanly'
Check (Test-Path $installed) 'installs to %LOCALAPPDATA%\Programs\Flick'
Check (Test-Path (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Flick.lnk')) 'adds a Start menu entry'
$un = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Flick' -ErrorAction SilentlyContinue
Check ($null -ne $un -and $un.UninstallString -match '--uninstall') 'adds an Installed apps entry with an uninstaller'
$run = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name Flick -ErrorAction SilentlyContinue
Check ($null -ne $run) 'starts at sign-in'
$sizeMB = [math]::Round((Get-Item $installed).Length / 1MB, 2)
$results.Add("INFO exe size $sizeMB MB")

# ------------------------------------------------------------------ text loop, dark
$base = @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Check (-not $flick.HasExited) 'Flick starts and stays running'
Check (LogHas 'starting') 'Flick logs its start'
Shot '01-first-run-composer-dark'
Check ((Hit 'composer' 'Send' 2) -eq $null) 'Send is off while the box is empty'
[In]::Type('Open Notepad and type hello from Flick')
Shot '02-typed-dark'
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=false scope=true') 'asks before opening an app'
Shot '03-approval-open-dark'
Check (Press 'pill' 'Allow') 'Always allow can be pressed'
Check (LogHas 'approval asked: confirm=false scope=true' 10) 'asks before using the app'
for ($i = 0; $i -lt 3; $i++) { if (Hit 'pill' 'Allow' 3) { Start-Sleep -Milliseconds 300; Shot "04-approval-step-$i-dark"; Press 'pill' 'Allow' | Out-Null } }
Check (LogHas 'task finished: verified' 30) 'Notepad task is verified from what Flick saw'
Shot '05-done-dark'
$np = Get-Process notepad -ErrorAction SilentlyContinue
Check ($null -ne $np) 'Notepad really opened'

# ------------------------------------------------------------------ Send waits, Deny stops it
Composer
[In]::Type('send it')
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true scope=false') 'Send waits for approval'
Start-Sleep -Milliseconds 600
Shot '06-send-approval-dark'
Check (Press 'pill' 'Deny') 'Deny can be pressed'
Check (LogHas 'task finished: blocked' 20) 'Deny stops the step and the result says so'
Shot '07-denied-dark'

# ------------------------------------------------------------------ Stop and pause
Composer
[In]::Type('count slowly')
[In]::Chord([uint16[]]@(0x0D))
Start-Sleep -Seconds 3
Shot '08-working-dark'
Check (Press 'pill' 'Pause') 'Pause can be pressed'
Check (LogHas 'task finished: stopped' 15) 'Pause stops the turn'
Start-Sleep -Milliseconds 500
Shot '09-paused-dark'

# ------------------------------------------------------------------ idle
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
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
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'what can you do|repeat that' })
[In]::Chord([uint16[]]@(0x1B))
CallKey
Start-Sleep -Milliseconds 900
Shot '10-call-hearing-dark'
Check (LogHas 'task finished: answer' 20) 'a spoken question is answered'
Start-Sleep -Milliseconds 600
Shot '11-call-reply-dark'
Check (Press 'pill' 'EndCall') 'End call can be pressed'
Shot '12-call-ended-dark'

# ------------------------------------------------------------------ light theme
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
[In]::Chord([uint16[]]@(0x1B))
Composer
[In]::Type('What is on my screen?')
Shot '13-composer-light'
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'task finished: answer' 20) 'typed question answered in light theme'
Start-Sleep -Milliseconds 600
Shot '14-answered-light'
Composer
Start-Sleep -Milliseconds 400
Shot '15-composer-answer-light'
[In]::Chord([uint16[]]@(0x1B))
Composer
[In]::Type('send it')
[In]::Chord([uint16[]]@(0x0D))
Check (LogHas 'approval asked: confirm=true' 20) 'Send asks in light theme too'
Start-Sleep -Milliseconds 600
Shot '16-send-approval-light'
Press 'pill' 'Deny' | Out-Null
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light'; FLICK_TEST_TRANSCRIPT = 'what can you do' })
[In]::Chord([uint16[]]@(0x1B))
CallKey
Start-Sleep -Milliseconds 900
Shot '17-call-hearing-light'
LogHas 'task finished: answer' 20 | Out-Null
Start-Sleep -Milliseconds 600
Shot '18-call-reply-light'
Press 'pill' 'EndCall' | Out-Null

# ------------------------------------------------------------------ reduced motion
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_REDUCED_MOTION = '1' })
[In]::Chord([uint16[]]@(0x1B))
Composer
Shot '19-reduced-motion-dark'
[In]::Chord([uint16[]]@(0x1B))

# ------------------------------------------------------------------ Nook link
$pipe = '\\.\pipe\Flick.Nook.ci'
$flick = Start-Flick ($base + @{ FLICK_NOOK_PIPE = $pipe }) @('--nook-test')
$env:FLICK_NOOK_PIPE = $pipe
$probe = Start-Process -FilePath $installed -ArgumentList '--nook-probe', '--portable' -PassThru -Wait -RedirectStandardOutput (Join-Path $Out 'nook-probe.txt')
Remove-Item Env:FLICK_NOOK_PIPE
$said = Get-Content (Join-Path $Out 'nook-probe.txt') -Raw
Check ($probe.ExitCode -eq 0) 'Nook client gets the hello and a full state'
Check ($said -match '"accessKey"' -and $said -match '"canSubmit"') 'Nook state carries every field'

# ------------------------------------------------------------------ uninstall
Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$u = Start-Process -FilePath $installed -ArgumentList '--uninstall', '--quiet' -PassThru -Wait
Start-Sleep -Seconds 5
Check ($u.ExitCode -eq 0) 'uninstaller exits cleanly'
Check (-not (Test-Path (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Flick.lnk'))) 'uninstall removes the Start menu entry'
Check ($null -eq (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Flick' -ErrorAction SilentlyContinue)) 'uninstall removes the Installed apps entry'
Check (-not (Test-Path $installed)) 'uninstall removes the program'

if (Test-Path $log) { Copy-Item $log (Join-Path $Out 'flick.log') }
$results | Set-Content (Join-Path $Out 'results.txt')
$results | ForEach-Object { Write-Host $_ }
if ($failures -gt 0) { Write-Host "$failures checks failed"; exit 1 }

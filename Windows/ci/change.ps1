# Windows changes around a Flick that is running: another theme, another screen size, a new taskbar, and Flick opened twice.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
# When a run stops early, keep a picture of what was in the way.
trap { Shot '99-stopped' 0; break }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Pc {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, string l, uint flags, uint ms, out IntPtr r);
    public static void Told(string what) { IntPtr r; SendMessageTimeout(new IntPtr(0xffff), 0x1A, IntPtr.Zero, what, 2, 2000, out r); }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct Mode {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string name; public ushort spec, driver, size, extra; public uint fields; public int x, y; public uint turn, fixedOut; public short color, duplex, yres, tt, collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string form; public ushort log; public uint bits, w, h, flags, hz, a, b, c, d, e, f, g, i; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string d, int n, ref Mode m);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsW(ref Mode m, uint flags);
    public static int Size(uint w, uint h) { var m = new Mode(); m.size = (ushort)Marshal.SizeOf(typeof(Mode)); EnumDisplaySettingsW(null, -1, ref m); m.w = w; m.h = h; m.fields = 0x180000; return ChangeDisplaySettingsW(ref m, 0); }
}
'@
Install-Flick
$look = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
function Set-Look([int]$light) {
    Set-ItemProperty $look AppsUseLightTheme $light -Type DWord; Set-ItemProperty $look SystemUsesLightTheme $light -Type DWord
    [Pc]::Told('ImmersiveColorSet'); Start-Sleep -Milliseconds 900
}
# How bright the pill is, from what is on the screen: its left end, clear of words.
function Bright() {
    $b = (Pill).box; $bmp = New-Object System.Drawing.Bitmap 1, 1
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen([int](($b[0] + $b[2]) / 2), [int]$b[1] + 5, 0, 0, $bmp.Size); $c = $bmp.GetPixel(0, 0); $g.Dispose(); $bmp.Dispose()
    return ($c.R + $c.G + $c.B) / 3
}
# Whether all of the pill is on the screen, and it still answers.
function Works([string]$when) {
    $s = Pill; $b = $s.box; $w = [In]::GetSystemMetrics(0); $h = [In]::GetSystemMetrics(1)
    Check ($s.visible -and $b[0] -ge 0 -and $b[1] -ge 0 -and $b[2] -le $w -and $b[3] -le $h) "the pill is all on the screen $when ($($b -join ',') in $w x $h)"
    Composer; Mark
    [In]::Type('what can you do'); [In]::Chord([uint16[]]@(0x0D))
    Check (LogHas 'task finished: answer' 15) "and a request is answered $when"
}

function Mic-Tip([string]$theme) {
    $mic = Hit 'pill' 'Talk' 3
    if (!$mic) { Check $false "the microphone is visible ($theme)"; return }
    [In]::Move($mic.x, $mic.y)
    Shot "tip-$theme" 1100
    [In]::Move(50, 200)
}

# ------------------------------------------------------------------ the theme
Set-Look 1
$flick = Start-Flick $base
Composer
$light = Bright; Shot '80-light'
Mic-Tip 'light'
Set-Look 0
$dark = Bright; Shot '81-dark'
Mic-Tip 'dark'
Check ($light -gt $dark + 60) "the pill follows Windows from light to dark while it is open ($([int]$light), then $([int]$dark))"
Set-Look 1
Check ((Bright) -gt $dark + 60) 'and back'
Works 'after the theme changed'

# ------------------------------------------------------------------ the size of the screen
$was = [In]::GetSystemMetrics(0), [In]::GetSystemMetrics(1)
$sizes = @(@(1920, 1080), @(1280, 720), @(800, 600)) | Where-Object { $_[0] -ne $was[0] }
foreach ($z in $sizes) {
    $said = [Pc]::Size($z[0], $z[1]); Start-Sleep -Milliseconds 1500
    if ($said -ne 0 -or [In]::GetSystemMetrics(0) -ne $z[0]) { $results.Add("INFO this PC has no $($z -join ' x ') screen"); continue }
    Shot "82-screen-$($z[0])"
    Works "at $($z -join ' x ')"
}
[Pc]::Size($was[0], $was[1]) | Out-Null; Start-Sleep -Milliseconds 1200
Works 'back at the first size'

# ------------------------------------------------------------------ a new taskbar
$old = (Get-Process explorer -ErrorAction SilentlyContinue).Id
Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
$end = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $end -and -not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 300 }
if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer }
Start-Sleep -Seconds 5
Check (-not $flick.HasExited) 'Flick goes on when the taskbar starts anew'
Works 'with the new taskbar'
Shot '83-new-taskbar'

# ------------------------------------------------------------------ opened again while it runs
Composer
[In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 500
Check (-not (Pill).visible) 'the pill is hidden before relaunch'
$second = Start-Process -FilePath $installed -PassThru
$end = (Get-Date).AddSeconds(8)
while ((Get-Date) -lt $end -and -not $second.HasExited) { Start-Sleep -Milliseconds 100 }
Check ($second.HasExited -and -not $flick.HasExited) 'opening Flick again leaves the one that runs'
Start-Sleep -Milliseconds 700
Check ((Pill).visible -and [In]::Front() -eq 'Flick pill') 'a second launch restores focus without a helping click'
[In]::Type('still here')
Start-Process -FilePath $menuLink
Start-Sleep -Seconds 1
Check ((Pill).visible -and [In]::Front() -eq 'Flick pill' -and (Pill).draft -eq 'still here') 'the installed shortcut finds the same open draft'
Shot '84-reopened'
Composer
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x2E))
Works 'after it was opened again'
Finish

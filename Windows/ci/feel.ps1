# How Flick feels: the taskbar button, and the pill's motion filmed one screen frame at a time. The numbers are
# taken from the pixels on the screen, not from what Flick says about itself.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$refs = @(Get-ChildItem "$PSHOME/ref" -Filter *.dll | ForEach-Object FullName) + @([System.Drawing.Bitmap].Assembly.Location) + @(Get-ChildItem $PSHOME -Filter 'System.Private.Windows*.dll' | ForEach-Object FullName)
Add-Type -ReferencedAssemblies $refs -IgnoreWarnings -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
public class Frame { public double At; public int Look, L, T, R, B, Lit; public byte[] Px; }
// The size and scaling of the screen. The scaling call is the one the Settings app makes.
public static class Screens {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(int a, int b, ref RECT r, int c);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(long pt, uint how);
    [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr m, int kind, out uint x, out uint y);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string name; public short spec, driver, size, extra; public int fields, px, py, orient, fixedOut;
        public short color, duplex, yres, tt, collate; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string form; public short log; public int bits, w, h, flags, hz;
        public int a, b, c, d, e, f, g, i; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string d, int n, ref DEVMODE m);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettings(ref DEVMODE m, int flags);
    [StructLayout(LayoutKind.Sequential)] struct LUID { public uint low; public int high; }
    [StructLayout(LayoutKind.Sequential)] struct HEADER { public int type, size; public LUID adapter; public uint id; }
    [StructLayout(LayoutKind.Sequential)] struct GETDPI { public HEADER h; public int min, now, max; }
    [StructLayout(LayoutKind.Sequential)] struct SETDPI { public HEADER h; public int to; }
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref GETDPI g);
    [DllImport("user32.dll")] static extern int DisplayConfigSetDeviceInfo(ref SETDPI g);
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint f, out uint p, out uint m);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint f, ref uint p, byte[] paths, ref uint m, byte[] modes, IntPtr t);
    static readonly int[] Steps = { 100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500 };
    public static void Aware() { SetProcessDpiAwarenessContext((IntPtr)(-4)); }
    public static Rectangle Work() { var r = new RECT(); SystemParametersInfo(0x30, 0, ref r, 0); return new Rectangle(r.L, r.T, r.R - r.L, r.B - r.T); }
    public static double Scale() { uint x, y; return GetDpiForMonitor(MonitorFromPoint(0, 1), 0, out x, out y) == 0 ? x / 96.0 : 1; }
    public static string Modes() { var l = new List<string>(); var m = new DEVMODE(); m.size = (short)Marshal.SizeOf(m); for (int n = 0; EnumDisplaySettings(null, n, ref m); n++) { var t = m.w + "x" + m.h; if (!l.Contains(t)) l.Add(t); } return string.Join(" ", l); }
    public static bool Size(int w, int h) { var m = new DEVMODE(); m.size = (short)Marshal.SizeOf(m); if (!EnumDisplaySettings(null, -1, ref m)) return false; m.w = w; m.h = h; m.fields = 0x80000 | 0x100000; return ChangeDisplaySettings(ref m, 0) == 0; }
    // Answers with the scaling it got.
    public static int SetScale(int percent) {
        uint p, m; if (GetDisplayConfigBufferSizes(2, out p, out m) != 0) return 0;
        var paths = new byte[p * 72]; var modes = new byte[m * 64];
        if (QueryDisplayConfig(2, ref p, paths, ref m, modes, IntPtr.Zero) != 0 || p == 0) return 0;
        var g = new GETDPI(); g.h.type = -3; g.h.size = Marshal.SizeOf(g); g.h.adapter.low = BitConverter.ToUInt32(paths, 0); g.h.adapter.high = BitConverter.ToInt32(paths, 4); g.h.id = BitConverter.ToUInt32(paths, 8);
        if (DisplayConfigGetDeviceInfo(ref g) != 0) return 0;
        int at = Math.Max(g.min, Math.Min(g.max, Array.IndexOf(Steps, percent) + g.min));
        var s = new SETDPI(); s.h = g.h; s.h.type = -4; s.h.size = Marshal.SizeOf(s); s.to = at;
        if (DisplayConfigSetDeviceInfo(ref s) != 0) return 0;
        return Steps[at - g.min];
    }
}
// Films a piece of the screen, one picture for each time Windows puts a new frame together.
public static class Film {
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint rop);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref HEAD bi, uint use, out IntPtr bits, IntPtr sec, uint off);
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    [StructLayout(LayoutKind.Sequential)] struct HEAD { public int size, w, h; public short planes, bits; public int comp, image, x, y, used, important, pad; }
    static Thread thread; static volatile bool on; static Stopwatch clock; static double mark;
    public static List<Frame> Frames; public static int W, H, Looks, Floor, MarkLook;
    public static void Start(int x, int y, int w, int h) {
        W = w; H = h; Frames = new List<Frame>(); Looks = 0; mark = 0; on = true; clock = Stopwatch.StartNew();
        thread = new Thread(() => {
            var screen = GetDC(IntPtr.Zero); var mem = CreateCompatibleDC(screen);
            var bi = new HEAD { size = 40, w = w, h = -h, planes = 1, bits = 32 };
            IntPtr bits; var dib = CreateDIBSection(mem, ref bi, 0, out bits, IntPtr.Zero, 0); var old = SelectObject(mem, dib);
            byte[] last = null;
            while (on) {
                DwmFlush();
                var at = clock.Elapsed.TotalMilliseconds;
                BitBlt(mem, 0, 0, w, h, screen, x, y, 0x00CC0020);
                var px = new byte[w * h * 4]; Marshal.Copy(bits, px, 0, px.Length); Looks++;
                if (last != null && ((ReadOnlySpan<byte>)px).SequenceEqual(last)) continue;
                last = px; Frames.Add(new Frame { At = at, Look = Looks, Px = px });
            }
            SelectObject(mem, old); DeleteObject(dib); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
        });
        thread.Priority = ThreadPriority.AboveNormal; thread.Start();
    }
    public static void Mark() { mark = clock.Elapsed.TotalMilliseconds; MarkLook = Looks; }
    // Every picture's box around what isn't the black behind it, or the blue light at the edge of the screen while Flick works, with times counted from the Mark.
    public static void Stop() {
        on = false; thread.Join();
        foreach (var f in Frames) {
            f.At -= mark; f.L = W; f.T = H; f.R = 0; f.B = 0;
            var cols = new int[W];
            for (int y = 0; y < H; y++) {
                int row = 0;
                for (int x = 0; x < W; x++) {
                    int i = (y * W + x) * 4;
                    if (f.Px[i + 2] > 26) { row++; cols[x]++; }
                }
                f.Lit += row;
                if (row > 3) { if (y < f.T) f.T = y; f.B = y + 1; }
            }
            // The widest piece is the pill. The + beside it has a motion of its own.
            for (int x = 0, from = -1; x <= W; x++) {
                bool lit = x < W && cols[x] > 3;
                if (lit && from < 0) from = x;
                if (!lit && from >= 0) { if (f.R <= f.L || x - from > f.R - f.L) { f.L = from; f.R = x; } from = -1; }
            }
            if (f.B == 0 || f.R == 0) { f.L = f.R = W / 2; f.T = f.B = Floor; }
        }
    }
    // The pictures side by side, for a person to look at.
    public static void Strip(string path, double from, double to, int most) {
        var use = Frames.FindAll(f => f.At >= from && f.At <= to); if (use.Count == 0) return;
        int n = Math.Min(most, use.Count), across = 4, w = W * 6 / 10, h = H * 6 / 10, down = (n + across - 1) / across;
        using (var sheet = new Bitmap(across * (w + 6), down * (h + 6))) {
            using (var g = Graphics.FromImage(sheet)) using (var font = new Font("Segoe UI", 11)) {
                g.Clear(Color.DimGray);
                for (int i = 0; i < n; i++) {
                    var f = use[n == 1 ? 0 : i * (use.Count - 1) / (n - 1)];
                    var pin = GCHandle.Alloc(f.Px, GCHandleType.Pinned);
                    using (var b = new Bitmap(W, H, W * 4, PixelFormat.Format32bppRgb, pin.AddrOfPinnedObject())) g.DrawImage(b, (i % across) * (w + 6), (i / across) * (h + 6), w, h);
                    pin.Free();
                    g.DrawString(f.At.ToString("0") + " ms", font, Brushes.Yellow, (i % across) * (w + 6) + 4, (i / across) * (h + 6) + 2);
                }
            }
            sheet.Save(path, ImageFormat.Png);
        }
    }
}
'@

[Screens]::Aware()
# ------------------------------------------------------------------ the desktop to film on
Install-Flick
Set-Setting 'pill_drop' $true
$script:drop = $true
$clicks = Join-Path $env:TEMP 'flick-under.log'
Add-Type -AssemblyName System.Windows.Forms
# The plain window, and which part of the screen to film, for the screen as it is now.
function Stage-Set() {
    if ($script:under) { Stop-Process -Id $script:under.Id -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 300 }
    Set-Content $clicks $null
    $script:under = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'under.ps1'), '-Log', $clicks -PassThru
    for ($i = 0; $i -lt 120 -and -not [In]::Shown('Flick Under'); $i++) { Start-Sleep -Milliseconds 250 }
    if (-not [In]::Shown('Flick Under')) { Check $false 'the plain window opens' }
    $script:area = [Screens]::Work()
    $k = [Screens]::Scale()
    $script:fw = [Math]::Min([int](760 * $k), $area.Width); $script:fh = [Math]::Min([int](420 * $k), $area.Height)
    $script:fx = $area.X + [int](($area.Width - $fw) / 2)
    $script:fy = if ($script:top) { $area.Y } else { $area.Bottom - $fh }
    $script:floor = if ($script:top) { 0 } else { $fh }
    $results.Add("INFO screen $([In]::GetSystemMetrics(0)) x $([In]::GetSystemMetrics(1)) at $([int](100 * $k))%, filming $fw x $fh at $fx,$fy")
}
$script:top = $false
Stage-Set

# Films one change and reads it. The last picture is where it came to rest.
$csv = Join-Path $Out 'motion.csv'; 'name,ms,left,top,right,bottom,lit' | Set-Content $csv
function Film([string]$name, [scriptblock]$act, [int]$ms = 1100) {
    [Film]::Floor = $floor
    [Film]::Start($fx, $fy, $fw, $fh); Start-Sleep -Milliseconds 200
    & $act
    Start-Sleep -Milliseconds $ms
    [Film]::Stop()
    $all = [Film]::Frames
    $all | ForEach-Object { "$name,$([math]::Round($_.At,1)),$($_.L),$($_.T),$($_.R),$($_.B),$($_.Lit)" } | Add-Content $csv
    $was = @($all | Where-Object { $_.At -le 0 })[-1]
    $new = @($all | Where-Object { $_.At -gt 0 })
    $until = if ($name -eq 'call-start') { 1050 } else { 700 }
    [Film]::Strip((Join-Path $Out "film-$name.png"), -1, $until, 16)
    if (-not $new.Count) { $results.Add("INFO $name`: nothing moved"); return [pscustomobject]@{ moved = $false; frames = 0; leap = 1.0; back = 0; first = 9999; begun = 99; end = 9999; was = $was; now = $was } }
    $now = $new[-1]
    # The moving part ends when every edge is within 2 px of its place for good.
    $edges = 'L', 'T', 'R', 'B'
    $end = 0; foreach ($f in $new) { foreach ($e in $edges) { if ([Math]::Abs($f.$e - $now.$e) -gt 2) { $end = $f.At } } }
    $moving = @($new | Where-Object { $_.At -le $end })
    # The biggest share of the way one edge covers in a twentieth of a second. This PC now and then takes longer for a picture,
    # and what moves at the right speed has gone further by then.
    $leap = 0.0; $prev = $was
    foreach ($f in $new) {
        foreach ($pair in @('L', 'R'), @('T', 'B')) {
            # The + comes out of the pill and touches it on the way, and then counts as its edge. A pill that grows both ways has
            # leapt only if both of its ends have.
            $shares = @(foreach ($e in $pair) {
                $way = [Math]::Abs($now.$e - $was.$e)
                if ($way -ge 24 -and $was.Lit -gt 200) { [Math]::Abs($f.$e - $prev.$e) / $way * 50 / [Math]::Max(50, $f.At - $prev.At) }
            })
            if ($shares.Count) { $share = ($shares | Measure-Object -Minimum).Minimum; if ($share -gt $leap) { $leap = $share } }
        }
        $prev = $f
    }
    # Counted in frames of this PC, which has no graphics card and shows about 20 a second. A frame without a change is a stall.
    $gaps = @(); for ($i = 1; $i -lt $moving.Count; $i++) { $gaps += $moving[$i].Look - $moving[$i - 1].Look }
    $gap = if ($gaps.Count) { ($gaps | Measure-Object -Maximum).Maximum } else { 0 }
    $stalls = @($gaps | Where-Object { $_ -gt 1 }).Count
    $results.Add("INFO $name`: first change $([math]::Round($new[0].At)) ms, still after $([math]::Round($end)) ms, $($moving.Count) pictures while moving of $([Film]::Looks) looks, longest wait $gap frames, $stalls times, biggest leap $([math]::Round($leap * 100))% of the way, $($was.L),$($was.T),$($was.R),$($was.B) -> $($now.L),$($now.T),$($now.R),$($now.B)")
    return [pscustomobject]@{ moved = $true; frames = $moving.Count; leap = $leap; first = $new[0].At; begun = $new[0].Look - [Film]::MarkLook; end = $end; gap = $gap; stalls = $stalls; was = $was; now = $now }
}
function Smooth($f, [string]$what) {
    # The hosted software desktop can coalesce compositor frames. Three
    # changed pictures still proves a transition without penalising that PC.
    $hz = 1000 * ([Film]::Looks - [Film]::MarkLook) / [Math]::Max(1, [Film]::Frames[-1].At)
    $needed = 3
    Check ($f.moved -and $f.frames -ge $needed) "$what is drawn as motion, in $($f.frames) pictures"
    Check ($f.moved -and $f.end -le 300 + 1000 / $hz) "$what rests by 300 ms plus one display frame ($([math]::Round($f.end)) ms)"
    # At the speed it has on the Mac, one of this PC's 20 pictures a second covers up to half the way. A jump is all of it.
    Check ($f.moved -and $f.leap -le 0.6) "$what never leaps ($([math]::Round($f.leap * 100))% at most)"
    Check ($f.moved -and $f.gap -le 2 -and $f.stalls -le 2) "$what never stands still on the way ($($f.gap) frames at most, $($f.stalls) times)"
}
# Where the pill is on the screen has to be where Flick says it is, to the pixel or two.
function Fits([string]$when) {
    # Less room than there is to the + and to the taskbar, or those would count as the pill.
    $room = 6; [Film]::Floor = 0; $clock = [Diagnostics.Stopwatch]::StartNew()
    # A PC without a graphics card takes some seconds over a large screen, so it may come to rest late, but it has to.
    do {
        Start-Sleep -Milliseconds 1500
        $b = (Pill).box
        [Film]::Start($b[0] - $room, $b[1] - $room, $b[2] - $b[0] + 2 * $room, $b[3] - $b[1] + 2 * $room); Start-Sleep -Milliseconds 120; [Film]::Stop()
        $f = [Film]::Frames[-1]
        $off = @(($f.L - $room), ($f.T - $room), ($f.R - $room - ($b[2] - $b[0])), ($f.B - $room - ($b[3] - $b[1])))
        $most = ($off | ForEach-Object { [Math]::Abs($_) } | Measure-Object -Maximum).Maximum
    } while ($most -gt 2 -and $clock.Elapsed.TotalSeconds -lt 6)
    if ($most -gt 2 -or $clock.Elapsed.TotalSeconds -gt 2.5) { $results.Add("INFO $when`: $([math]::Round($clock.Elapsed.TotalSeconds, 1)) s, off by $($off -join ', '), box $($b -join ','), $([Under]::Told('Flick pill'))") }
    if ($most -gt 2) { [Film]::Strip((Join-Path $Out "off-$($when -replace '\W+', '-').png"), -99999, 99999, 1) }
    Check ($most -le 2) "$when, the pill is as large as it should be and where it should be (off by $($off -join ', '))"
}
function Away() { [In]::Move($area.X + 12, $area.Y + 200); Start-Sleep -Milliseconds 700 }

# ------------------------------------------------------------------ the taskbar button
$flick = Start-Flick ($base + @{ FLICK_THEME = 'light' })
Away
function Taskbar-Button() {
    $byClass = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ClassNameProperty, 'Shell_TrayWnd')
    $tray = [System.Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', $byClass)
    $kind = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $all = @($tray.FindAll('Descendants', $kind))
    $script:names = $all | ForEach-Object { $_.Current.Name }
    return @($all | Where-Object { $_.Current.Name -match '^Flick( |$)' })
}
$button = Taskbar-Button
$results.Add("INFO taskbar buttons: $($names -join ' | ')")
Check ($button.Count -eq 1) "Flick has one button on the taskbar ($($button.Count))"
Shot 'taskbar'
function Find-Button() {
    $b = Taskbar-Button
    if (-not $b.Count) { return $false }
    $r = $b[0].Current.BoundingRectangle
    $script:bx = [int]($r.X + $r.Width / 2); $script:by = [int]($r.Y + $r.Height / 2)
    $results.Add("INFO the button is at $bx,$by")
    return $true
}
if (Find-Button) {
    # A second click is another request to type. Escape still hides the pill.
    [In]::Click($bx, $by); Start-Sleep -Milliseconds 700
    Check ((Pill).visible -and [In]::Front() -eq 'Flick pill') 'a click keeps the open pill ready to type'
    [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 900
    Check (-not (Pill).visible) 'Escape puts it away'
    Mark
    $open = Film 'open' { [In]::Click($bx, $by); [Film]::Mark() }
    Check ((Pill).visible -and (Pill).typing -and [In]::Front() -eq 'Flick pill') 'a click on the button opens Flick, ready to type'
    Check ('NewFlick' -notin (Pill).row.act) 'no + before hover'
    Check ($open.moved -and $open.begun -le 5) "it comes up over the taskbar within 5 frames, which is 83 ms at 60 a second ($($open.begun) frames, $([math]::Round($open.first)) ms here)"
    # This desktop shows 20 pictures a second, and the small pill is there in about 100 ms. One that simply appears is one picture.
    Check ($open.frames -ge 2) "it rises as motion, in $($open.frames) pictures"
    # Springs were set as on the Mac, yet took up to a second here: Windows means something else by a spring's period.
    Check ($open.end -le 650) "it is in its place within 650 ms of the click ($([math]::Round($open.end)) ms)"
    Check ($open.gap -le 2 -and $open.stalls -le 2) "it never stands still on the way ($($open.gap) frames at most, $($open.stalls) times)"
    Shot 'opened'
    Fits 'opened from the taskbar'
    $close = Film 'close' { [In]::Chord([uint16[]]@(0x1B)); [Film]::Mark() }
    Check (-not (Pill).visible -and $close.now.Lit -lt 200) 'Escape leaves no part of the pill behind'
    $null = Film 'shortcut' { [In]::Chord([uint16[]]@(0x11,0x12,0x27)); [Film]::Mark() }
    Check ([In]::Front() -eq 'Flick pill') 'the shortcut opens ready for typing'
    # Faster than it can open: it ends as the last click says.
    foreach ($i in 1..4) { [In]::Click($bx, $by); Start-Sleep -Milliseconds 90 }
    Start-Sleep -Milliseconds 1200
    Check ((Pill).visible -and [In]::Front() -eq 'Flick pill') 'four quick clicks keep the keyboard in the pill'
    Shot 'after-quick-clicks'
}
Composer

# ------------------------------------------------------------------ changing shape
Mark
[In]::Type('slowly count')
$f = Film 'to-working' { [In]::Chord([uint16[]]@(0x0D)); [Film]::Mark() }
# A short request and its progress have exactly the same outline. Content alone changes.
Check ($f.moved -and $f.first -le 300) "the current step appears promptly ($([math]::Round($f.first)) ms)"
Check ($f.now.Lit -gt 0 -and [Math]::Abs($f.now.T - $f.was.T) -le 2) 'no height change on Enter'
Check (LogHas 'task finished' 30) 'the task ends'
Start-Sleep -Milliseconds 900
Shot 'answer'
Fits 'with an answer'
Away
for ($i = 0; $i -lt 70 -and (Pill).width -gt 60; $i++) { [In]::Move($area.X + 12 + ($i % 5), $area.Y + 200); [In]::Nudge(); Start-Sleep -Milliseconds 400 }
Check ((Pill).width -le 60) "the pill rests as a drop, $((Pill).width) wide"
Shot 'drop'
Fits 'as a drop'
# Beside the drop belongs to whatever is under it, once the pill has let go of the room it shrank from. That takes 1.5 s at most.
Start-Sleep -Milliseconds 1700
$h = Hit 'pill' 'Composer' 3
if ($h) {
    Clear-Content $clicks
    foreach ($dx in -120, 120) { [In]::Click($h.x + $dx, $h.y); Start-Sleep -Milliseconds 300 }
    $null = Soon { @(Get-Content $clicks).Count -ge 2 }
    $got = @(Get-Content $clicks).Count
    Check ($got -eq 2) "clicks beside the drop reach the window under it ($got of 2)"
    Away
    $f = Film 'drop-to-open' { [In]::Move($h.x, $h.y); [Film]::Mark() }
    Smooth $f 'the drop opening under the pointer'
    $f = Film 'open-to-drop' { [In]::Move($area.X + 12, $area.Y + 200); [Film]::Mark() } 1500
    Smooth $f 'the pill closing into a drop'
} else { Check $false 'the drop can be found' }
Composer
[In]::Type('a longer thought that has to go on to a second line because the pill is only so wide and I keep ')
Start-Sleep -Milliseconds 500
Shot 'long'
Fits 'with two lines'
$f = Film 'grow' { [In]::Type('talking about what I would like it to do for me today and tomorrow'); [Film]::Mark() } 700
Check ($f.now.T -le $f.was.T -and $f.leap -le 1) "the pill grows upward with the words and stays where it was below ($($f.was.B) -> $($f.now.B))"
Check ([Math]::Abs($f.now.B - $f.was.B) -le 2) 'its lower edge does not move while it grows'
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x2E)); Start-Sleep -Milliseconds 500
[In]::Type('what can you do')
$f = Film 'to-answer' { [In]::Chord([uint16[]]@(0x0D)); [Film]::Mark() } 2500
Check ($f.moved -and $f.leap -le 0.6) "the answer opens without a leap ($([math]::Round($f.leap * 100))% at most)"
Shot 'answered'
# Taken somewhere else by its handle, to the top edge, and home again with a double click.
Composer
$home1 = (Pill).box
$g = Hit 'pill' 'Grip' 3
if ($g) {
    Check (LogLacks "the pill's canvas moved") 'the window under the pill never moved while it changed shape'
    $f = Film 'drag' { [Film]::Mark(); [In]::Drag($g.x, $g.y, -110, -240) } 200
    $gone = @([Film]::Frames | Where-Object { $_.Lit -lt $f.was.Lit / 2 }).Count
    Check ($gone -eq 0) "the pill can be seen all the way while it is dragged ($gone pictures without it)"
    # The pointer only goes up here, so a picture in which the pill is lower than the one before is a jump.
    $jumps = 0; $last = $null
    foreach ($p in [Film]::Frames) { if ($last -and $p.T - $last.T -gt 8) { $jumps++ }; $last = $p }
    Check ($jumps -eq 0) "it never jumps back on the way or when it is let go ($jumps times)"
    $there = (Pill).box
    Check ([Math]::Abs($there[0] - $home1[0] + 110) -le 6 -and [Math]::Abs($there[1] - $home1[1] + 240) -le 6) "it goes where it is taken ($($there -join ','))"
    Fits 'after a drag'; Shot 'dragged'
    $g = Hit 'pill' 'Grip' 3; [In]::Drag($g.x, $g.y, 60, 20 - $g.y)
    Fits 'at the top edge'; Shot 'docked'
    $g = Hit 'pill' 'Grip' 3; [In]::Click($g.x, $g.y); [In]::Click($g.x, $g.y); Start-Sleep -Milliseconds 700
    $back = (Pill).box
    # The reply can time out during a drag. Home is the bottom centre, whatever its width.
    $dx = ($back[0] + $back[2] - $home1[0] - $home1[2]) / 2
    Check ([Math]::Abs($dx) -le 2 -and [Math]::Abs($back[3] - $home1[3]) -le 2) "a double click brings it home ($($back -join ','))"
    Fits 'home again'
    Check (LogLacks "the pill's canvas moved") 'nor was the window laid out anew after a drag'
} else { Check $false 'the pill has a handle' }

# ------------------------------------------------------------------ dark, and what it costs
Away
# Someone who talks for some time, so it is still only listening while this looks.
$long = 'slowly count ' + ('and then a little further ' * 9)
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = $long })
Composer; Shot 'dark-open'
$null = Film 'call-start' { [In]::Chord([uint16[]]@(0x11,0x12,0xBE)); [Film]::Mark() }
Start-Sleep -Milliseconds 1100
Shot 'dark-call'
# The dot on the taskbar button, by its colour on the screen.
function Dot([string]$name, [int]$r, [int]$g, [int]$b) {
    Shot "sign-$name"
    $button = Taskbar-Button; if (-not $button.Count) { return 0 }
    $at = $button[0].Current.BoundingRectangle
    $bmp = New-Object System.Drawing.Bitmap ([int]$at.Width), ([int]$at.Height)
    $gr = [System.Drawing.Graphics]::FromImage($bmp); $gr.CopyFromScreen([int]$at.X, [int]$at.Y, 0, 0, $bmp.Size); $gr.Dispose()
    $n = 0
    for ($y = 0; $y -lt $bmp.Height; $y++) { for ($x = 0; $x -lt $bmp.Width; $x++) { $p = $bmp.GetPixel($x, $y); if ([Math]::Abs($p.R - $r) + [Math]::Abs($p.G - $g) + [Math]::Abs($p.B - $b) -lt 60) { $n++ } } }
    $bmp.Dispose(); return $n
}
$green = Dot 'listening' 48 209 88
Check ($green -ge 15) "the taskbar button shows that Flick listens ($green green pixels)"
$p = Get-Process -Id $flick.Id; $c0 = $p.TotalProcessorTime.TotalMilliseconds; Start-Sleep -Seconds 3; $p.Refresh()
$results.Add("INFO CPU during a call: $([math]::Round(($p.TotalProcessorTime.TotalMilliseconds - $c0) / 30, 1))% of one core")
$null = Film 'call-end' { [In]::Chord([uint16[]]@(0x11,0x12,0xBE)); [Film]::Mark() }
Composer
$b = (Pill).box
$null = Film 'plus' { [In]::Move(($b[0]+20),($b[3]-16)); [Film]::Mark() }
$plus = Hit 'row' 'NewFlick' 3
if ($plus) { $null = Film 'side' { [In]::Click($plus.x,$plus.y); [Film]::Mark() } }
Check ((Pill).flicks -eq 2) 'the + creates a second Flick'
Check (Settings-Box) 'Settings opens'
$tab = Hit 'settings' 'Page(2)' 3
if ($tab) {
    $old = $fy; $fy = $tab.y - 70
    $null = Film 'settings' { [In]::Click($tab.x,$tab.y); [Film]::Mark() }
    $fy = $old
}
Away
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Composer; [In]::Type('send it')
$null = Film 'question' { [In]::Chord([uint16[]]@(0x0D)); [Film]::Mark() } 1500
Check ($null -ne (Hit 'pill' 'Deny' 8)) 'a question waits'
$amber = Dot 'asks' 255 159 10
Check ($amber -ge 15) "the taskbar button shows that Flick needs you ($amber amber pixels)"
Press 'pill' 'Deny' | Out-Null
Start-Sleep -Seconds 1; Composer; [In]::Type('slowly count'); [In]::Chord([uint16[]]@(0x0D)); Start-Sleep -Seconds 1
$blue = Dot 'working' 47 140 255
Check ($blue -ge 15) "the taskbar button shows that Flick works ($blue blue pixels)"
if (Find-Button) { [In]::Move($bx,$by); Shot 'taskbar-preview' 1500 }
Mark
Check (Press 'pill' 'Stop') 'Stop is reachable after hovering over the taskbar'
Check (LogHas 'task finished: stopped' 5) 'the preview did not take the Stop click'
Start-Sleep -Seconds 1
$left = (Dot 'done' 47 140 255) + (Dot 'done' 255 159 10) + (Dot 'done' 48 209 88)
Check ($left -lt $blue) "and the dot goes when it is done ($left)"

# ------------------------------------------------------------------ the same click on other screens
$results.Add("INFO screen sizes: $([Screens]::Modes())")
$wide = @{ w = 1920; h = 1080 }; $small = @{ w = 1280; h = 720 }
$ways = @(
    @{ name = 'wide-100'; size = $wide; scale = 100; theme = 'light' },
    @{ name = 'wide-125'; size = $wide; scale = 125; theme = 'dark' },
    @{ name = 'wide-150'; size = $wide; scale = 150; theme = 'light' },
    @{ name = 'small-100'; size = $small; scale = 100; theme = 'dark' },
    @{ name = 'top'; size = $wide; scale = 100; theme = 'light'; top = $true },
    @{ name = 'still'; size = $wide; scale = 100; theme = 'light'; still = $true },
    @{ name = 'busy'; size = $wide; scale = 100; theme = 'light'; busy = $true }
)
foreach ($way in $ways) {
    $n = $way.name
    if (-not [Screens]::Size($way.size.w, $way.size.h)) { Skip "$n`: this PC has no $($way.size.w) x $($way.size.h) screen"; continue }
    Start-Sleep -Seconds 1
    $got = [Screens]::SetScale($way.scale)
    Start-Sleep -Seconds 2
    if ($got -ne $way.scale) { Skip "$n`: scaling $($way.scale)% is not to be had here, only $got%" }
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Milliseconds 500
    $script:top = [bool]$way.top; Set-Setting 'pill_top' $script:top
    Stage-Set
    $more = @{ FLICK_THEME = $way.theme }; if ($way.still) { $more.FLICK_REDUCED_MOTION = '1' }
    $flick = Start-Flick ($base + $more)
    Away
    if (-not (Find-Button)) { Check $false "$n`: Flick is on the taskbar"; continue }
    if ((Pill).visible) { [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 900 }
    $load = @(); if ($way.busy) { $load = 1..([Environment]::ProcessorCount) | ForEach-Object { Start-Process pwsh -ArgumentList '-NoProfile', '-Command', 'while ($true) { [math]::Sqrt(2) | Out-Null }' -WindowStyle Hidden -PassThru }; Start-Sleep -Seconds 3 }
    # Several times: once says little.
    $firsts = @(); $fine = 0; $frames = @(); $gaps = @(); $leaps = @(); $drift = 0
    foreach ($t in 1..5) {
        $f = Film "$n-$t" { [In]::Click($bx, $by); [Film]::Mark() } 1000
        if ($f.moved -and (Pill).visible) { $fine++ }
        $firsts += $f.begun; $frames += $f.frames; $gaps += $f.gap; $leaps += $f.leap
        # With reduced motion it may fade, but not travel: as soon as most of it shows, it is where it stays.
        if ($way.still) { foreach ($p in [Film]::Frames) { if ($p.At -gt 0 -and $p.Lit -gt $f.now.Lit * 0.9) { $drift = [Math]::Max($drift, [Math]::Max([Math]::Abs($p.T - $f.now.T), [Math]::Abs($p.L - $f.now.L))) } } }
        if ($t -eq 1) { Shot "way-$n" 0 }
        [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 900
        # Whether it went, not how fast: that is filmed on the way in. This PC may be slow to say so.
        for ($w = 0; $w -lt 10 -and (Pill).visible; $w++) { Start-Sleep -Milliseconds 200 }
        if ((Pill).visible) { $fine-- }
    }
    $load | Stop-Process -Force -ErrorAction SilentlyContinue
    $sorted = @($firsts | Sort-Object)
    $results.Add("INFO $n`: first change after a click, median $($sorted[2]) frames, worst $($sorted[4])")
    $mid = { param($all) @($all | Sort-Object)[2] }
    $results.Add("INFO $n`: pictures $($frames -join ' '), longest waits $($gaps -join ' ') frames, biggest leaps $(@($leaps | ForEach-Object { [math]::Round($_ * 100) }) -join ' ')%")
    if ($way.still) { Check ($drift -le 3) "$n`: with reduced motion it does not travel ($drift px)" }
    else {
        # A PC with every processor taken may drop pictures, but the pill still has to move and get there.
        # The small pill is in view for about 100 ms of its rise, which is two or three of this desktop's 20 pictures a second. A
        # pill that is simply there is one picture. How smooth it is in between can only be seen on a PC with a graphics card.
        $most = if ($way.busy) { 5 } else { 2 }
        Check ((& $mid $frames) -ge 2) "$n`: it opens as motion, in $(& $mid $frames) pictures"
        Check ((& $mid $gaps) -le $most) "$n`: it never stands still on the way ($(& $mid $gaps) frames)"
    }
    Check ($sorted[2] -le $(if ($way.busy) { 8 } else { 5 })) "$n`: it starts at once ($($sorted[2]) frames)"
    [In]::Click($bx, $by); Fits "$n`: open"
    Check ($fine -eq 5) "$n`: the button opened and put away the pill $fine of 5 times"
    Check ($f.now.L -gt 0 -and $f.now.R -lt $fw -and $f.now.T -ge 0 -and $f.now.B -le $fh) "$n`: the whole pill is on the screen"
}
Set-Setting 'pill_top' $false
if ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch') { . "$PSScriptRoot/capsules.ps1" }
Stop-Process -Id $under.Id -Force -ErrorAction SilentlyContinue
Finish

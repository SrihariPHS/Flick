# How Flick feels: the taskbar button, and the pill's motion filmed one screen frame at a time. The numbers are
# taken from the pixels on the screen, not from what Flick says about itself.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$refs = @([System.Drawing.Bitmap].Assembly.Location, [System.Drawing.Color].Assembly.Location) + @(Get-ChildItem $PSHOME -Filter 'System.Private.Windows*.dll' | ForEach-Object FullName)
Add-Type -ReferencedAssemblies $refs -IgnoreWarnings -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
public class Frame { public double At; public int L, T, R, B, Lit; public byte[] Px; }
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
    public static List<Frame> Frames; public static int W, H, Looks;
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
                last = px; Frames.Add(new Frame { At = at, Px = px });
            }
            SelectObject(mem, old); DeleteObject(dib); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
        });
        thread.Priority = ThreadPriority.AboveNormal; thread.Start();
    }
    public static void Mark() { mark = clock.Elapsed.TotalMilliseconds; }
    // Every picture's box around what isn't the black behind it, with times counted from the Mark.
    public static void Stop() {
        on = false; thread.Join();
        foreach (var f in Frames) {
            f.At -= mark; f.L = W; f.T = H; f.R = 0; f.B = 0;
            var cols = new int[W];
            for (int y = 0; y < H; y++) {
                int row = 0;
                for (int x = 0; x < W; x++) {
                    int i = (y * W + x) * 4;
                    if (f.Px[i] + f.Px[i + 1] + f.Px[i + 2] > 150) { row++; cols[x]++; }
                }
                f.Lit += row;
                if (row > 3) { if (y < f.T) f.T = y; f.B = y + 1; }
            }
            for (int x = 0; x < W; x++) if (cols[x] > 3) { if (x < f.L) f.L = x; f.R = x + 1; }
            if (f.B == 0 || f.R == 0) { f.L = f.R = W / 2; f.T = f.B = H; }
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

# ------------------------------------------------------------------ the desktop to film on
Install-Flick
Set-Setting 'pill_drop' $true
$script:drop = $true
$clicks = Join-Path $env:TEMP 'flick-under.log'; Remove-Item $clicks -ErrorAction SilentlyContinue; New-Item -ItemType File $clicks | Out-Null
$under = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $PSScriptRoot 'under.ps1'), '-Log', $clicks -PassThru
for ($i = 0; $i -lt 120 -and -not [In]::Shown('Flick Under'); $i++) { Start-Sleep -Milliseconds 250 }
Check ([In]::Shown('Flick Under')) 'the plain window opens'
Add-Type -AssemblyName System.Windows.Forms
$area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$fw = [Math]::Min(760, $area.Width); $fh = 420
$fx = $area.X + [int](($area.Width - $fw) / 2); $fy = $area.Bottom - $fh
$results.Add("INFO screen $([System.Windows.Forms.Screen]::PrimaryScreen.Bounds), filming $fw x $fh at $fx,$fy")

# Films one change and reads it. The last picture is where it came to rest.
$csv = Join-Path $Out 'motion.csv'; 'name,ms,left,top,right,bottom,lit' | Set-Content $csv
function Film([string]$name, [scriptblock]$act, [int]$ms = 1100) {
    [Film]::Start($fx, $fy, $fw, $fh); Start-Sleep -Milliseconds 200
    & $act
    Start-Sleep -Milliseconds $ms
    [Film]::Stop()
    $all = [Film]::Frames
    $all | ForEach-Object { "$name,$([math]::Round($_.At,1)),$($_.L),$($_.T),$($_.R),$($_.B),$($_.Lit)" } | Add-Content $csv
    $was = @($all | Where-Object { $_.At -le 0 })[-1]
    $new = @($all | Where-Object { $_.At -gt 0 })
    [Film]::Strip((Join-Path $Out "film-$name.png"), -1, 700, 16)
    if (-not $new.Count) { $results.Add("INFO $name`: nothing moved"); return [pscustomobject]@{ moved = $false; frames = 0; leap = 1.0; back = 0; first = 9999; end = 9999; was = $was; now = $was } }
    $now = $new[-1]
    # The moving part ends when every edge is within 2 px of its place for good.
    $edges = 'L', 'T', 'R', 'B'
    $end = 0; foreach ($f in $new) { foreach ($e in $edges) { if ([Math]::Abs($f.$e - $now.$e) -gt 2) { $end = $f.At } } }
    $moving = @($new | Where-Object { $_.At -le $end })
    # The biggest share of the way one edge covers from one picture to the next, against the time between them.
    $leap = 0.0; $prev = $was
    foreach ($f in $new) {
        foreach ($e in $edges) {
            $way = [Math]::Abs($now.$e - $was.$e)
            if ($way -ge 24 -and $was.Lit -gt 200) { $share = [Math]::Abs($f.$e - $prev.$e) / $way; if ($share -gt $leap) { $leap = $share } }
        }
        $prev = $f
    }
    $gaps = @(); for ($i = 1; $i -lt $moving.Count; $i++) { $gaps += $moving[$i].At - $moving[$i - 1].At }
    $gap = if ($gaps.Count) { ($gaps | Measure-Object -Maximum).Maximum } else { 0 }
    $results.Add("INFO $name`: first change $([math]::Round($new[0].At)) ms, still after $([math]::Round($end)) ms, $($moving.Count) pictures while moving of $([Film]::Looks) looks, longest wait $([math]::Round($gap)) ms, biggest leap $([math]::Round($leap * 100))% of the way, $($was.L),$($was.T),$($was.R),$($was.B) -> $($now.L),$($now.T),$($now.R),$($now.B)")
    return [pscustomobject]@{ moved = $true; frames = $moving.Count; leap = $leap; first = $new[0].At; end = $end; gap = $gap; was = $was; now = $now }
}
function Smooth($f, [string]$what) {
    Check ($f.moved -and $f.frames -ge 8) "$what is drawn as motion, in $($f.frames) pictures"
    Check ($f.moved -and $f.leap -le 0.4) "$what never leaps ($([math]::Round($f.leap * 100))% at most)"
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
if ($button.Count) {
    $r = $button[0].Current.BoundingRectangle
    $bx = [int]($r.X + $r.Width / 2); $by = [int]($r.Y + $r.Height / 2)
    $results.Add("INFO the button is at $bx,$by")
    # Begin from put away, however Flick opened.
    if ((Pill).visible) { [In]::Click($bx, $by); Start-Sleep -Milliseconds 900 }
    if ((Pill).visible) { [In]::Click($bx, $by); Start-Sleep -Milliseconds 900 }
    Check (-not (Pill).visible) 'a click on the button puts the open pill away'
    Mark
    $open = Film 'open' { [In]::Click($bx, $by); [Film]::Mark() }
    Check ((Pill).visible -and (Pill).typing -and [In]::Front() -eq 'Flick pill') 'a click on the button opens Flick, ready to type'
    Check ($open.moved -and $open.first -lt 150) "it starts opening within 150 ms ($([math]::Round($open.first)) ms)"
    Check ($open.frames -ge 8) "it rises as motion, in $($open.frames) pictures"
    Shot 'opened'
    $close = Film 'close' { [In]::Click($bx, $by); [Film]::Mark() }
    Check (-not (Pill).visible -and $close.now.Lit -lt 200) 'a second click puts it away'
    # Faster than it can open: it ends as the last click says.
    foreach ($i in 1..5) { [In]::Click($bx, $by); Start-Sleep -Milliseconds 90 }
    Start-Sleep -Milliseconds 1200
    Check ((Pill).visible) 'five quick clicks end with it open'
    Shot 'after-quick-clicks'
}
Composer

# ------------------------------------------------------------------ changing shape
Mark
[In]::Type('slowly count')
$f = Film 'to-working' { [In]::Chord([uint16[]]@(0x0D)); [Film]::Mark() }
Smooth $f 'the open pill turning into a drop'
Check (LogHas 'task finished' 30) 'the task ends'
Start-Sleep -Milliseconds 900
Shot 'answer'
Away
for ($i = 0; $i -lt 70 -and (Pill).width -gt 60; $i++) { [In]::Move($area.X + 12 + ($i % 5), $area.Y + 200); [In]::Nudge(); Start-Sleep -Milliseconds 400 }
Check ((Pill).width -le 60) "the pill rests as a drop, $((Pill).width) wide"
Shot 'drop'
# Beside the drop belongs to whatever is under it.
$h = Hit 'pill' 'Composer' 3
if ($h) {
    Clear-Content $clicks
    foreach ($dx in -120, 120) { [In]::Click($h.x + $dx, $h.y); Start-Sleep -Milliseconds 300 }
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
$f = Film 'grow' { [In]::Type('talking about what I would like it to do for me today and tomorrow'); [Film]::Mark() } 700
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x2E)); Start-Sleep -Milliseconds 500
[In]::Type('what can you do')
$f = Film 'to-answer' { [In]::Chord([uint16[]]@(0x0D)); [Film]::Mark() } 2500
Shot 'answered'
Check (LogLacks "the pill's canvas moved") 'the window under the pill never moved while it changed shape'

# ------------------------------------------------------------------ dark, and what it costs
Away
$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark'; FLICK_TEST_TRANSCRIPT = 'slowly count'; FLICK_TEST_GAP = '4000' })
Composer; Shot 'dark-open'
CallKey; Start-Sleep -Milliseconds 1500
Shot 'dark-call'
$p = Get-Process -Id $flick.Id; $c0 = $p.TotalProcessorTime.TotalMilliseconds; Start-Sleep -Seconds 3; $p.Refresh()
$results.Add("INFO CPU during a call: $([math]::Round(($p.TotalProcessorTime.TotalMilliseconds - $c0) / 30, 1))% of one core")
Press 'pill' 'EndCall' | Out-Null
Stop-Process -Id $under.Id -Force -ErrorAction SilentlyContinue
Finish

# Opens and quits Flick over and over, at different moments, with and without setup done. One that stays behind would keep the
# next from opening, so none may.
param([Parameter(Mandatory)][string]$Exe, [int]$Times = 40)
$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class W {
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowExW(IntPtr p, IntPtr a, string c, string t);
  [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static bool Has(int pid) { var h = IntPtr.Zero; while ((h = FindWindowExW(IntPtr.Zero, h, "Flick.Host", null)) != IntPtr.Zero) { uint p; GetWindowThreadProcessId(h, out p); if (p == pid) return true; } return false; }
  public static bool Close(int pid) { var h = IntPtr.Zero; while ((h = FindWindowExW(IntPtr.Zero, h, "Flick.Host", null)) != IntPtr.Zero) { uint p; GetWindowThreadProcessId(h, out p); if (p == pid) return PostMessageW(h, 16, IntPtr.Zero, IntPtr.Zero); } return false; }
}
'@
$dir = Join-Path ([IO.Path]::GetTempPath()) "flick-exit"; New-Item "$dir\d", "$dir\l" -ItemType Directory -Force | Out-Null
Copy-Item $Exe "$dir\Flick.exe" -Force
$env:FLICK_DATA = "$dir\d"; $env:FLICK_LOCAL = "$dir\l"; $env:FLICK_FAKE_AGENT = '1'; $env:FLICK_NOOK = "$dir\none.exe"
$stuck = 0; $slow = 0; $most = 0
foreach ($i in 1..$Times) {
    # Set up in every other round, so both the guide and the pill are quit.
    if ($i % 2) { Remove-Item "$dir\d\settings.json" -ErrorAction Ignore } else { '{"welcomed":true,"pill_open":true}' | Set-Content "$dir\d\settings.json" }
    $p = Start-Process "$dir\Flick.exe" -ArgumentList '--portable' -PassThru
    $end = (Get-Date).AddSeconds(8); Start-Sleep -Milliseconds (300 + 90 * ($i % 14)); while (-not [W]::Close($p.Id) -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 50 }
    $t = [Diagnostics.Stopwatch]::StartNew()
    if ($p.WaitForExit(5000)) { $most = [math]::Max($most, $t.ElapsedMilliseconds); if ($t.ElapsedMilliseconds -gt 1000) { $slow++ } }
    else { $stuck++; Write-Host "   round $i ($(if ($i % 2) { 'guide' } else { 'pill' })): still here after 5 s, threads $($p.Threads.Count): $(($p.Threads | ForEach-Object { "$($_.ThreadState)/$($_.WaitReason)" }) -join ' ')"; Stop-Process -Id $p.Id -Force; Start-Sleep -Milliseconds 300 }
}
Write-Host "$($Times - $stuck) of $Times left, $slow took over a second, longest $most ms"; Get-Content "$dir\l\flick.log" -Tail 4 -ErrorAction Ignore
# Quit and opened again at once: the new one has to come up.
$missing = 0; $p = Start-Process "$dir\Flick.exe" -ArgumentList '--portable' -PassThru; Start-Sleep 2
foreach ($i in 1..8) {
    [void][W]::Close($p.Id); Start-Sleep -Milliseconds (40 * $i); $p = Start-Process "$dir\Flick.exe" -ArgumentList '--portable' -PassThru; Start-Sleep -Milliseconds 1800
    if ($p.HasExited -or -not [W]::Has($p.Id)) { $missing++; Write-Host "   opened again $(40 * $i) ms after quitting, and nothing came"; $p = Start-Process "$dir\Flick.exe" -ArgumentList '--portable' -PassThru; Start-Sleep 2 }
}
[void][W]::Close($p.Id); Write-Host "$(8 - $missing) of 8 opened again at once"
if ($stuck -or $missing) { exit 1 }

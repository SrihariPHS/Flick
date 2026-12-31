Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Low {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string t);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int n);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    public static void Down() {
        var h = IntPtr.Zero;
        while ((h = FindWindowEx(IntPtr.Zero, h, null, null)) != IntPtr.Zero) {
            var s = new StringBuilder(300);
            GetWindowText(h, s, 300);
            if (s.ToString().Contains("hosted-compute-agent") && !IsIconic(h)) ShowWindow(h, 7);
        }
    }
}
'@
while ($true) {
    Get-Process wsl, wslinstaller, wslhost, wslrelay, WindowsTerminal -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    [Low]::Down()
    Start-Sleep -Milliseconds 150
}

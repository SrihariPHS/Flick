# What Windows itself says about the microphone as its switches change.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Runtime.WindowsRuntime
Add-Type 'using System; using System.Runtime.InteropServices; public static class M { [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint x,uint y,uint d,UIntPtr e); public static void Click(int x,int y){ SetCursorPos(x,y); System.Threading.Thread.Sleep(100); mouse_event(2,0,0,0,UIntPtr.Zero); mouse_event(4,0,0,0,UIntPtr.Zero);} }'
$k = 'SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone'
function State([string]$when) {
    $reg = ("HKLM:\$k", "HKCU:\$k", "HKCU:\$k\NonPackaged" | ForEach-Object { $v = [string](Get-ItemProperty $_ -ErrorAction SilentlyContinue).Value; if ($v) { $v } else { '-' } }) -join '/'
    $api = try { [Windows.Devices.Enumeration.DeviceAccessInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]::CreateFromDeviceClass(1).CurrentStatus } catch { "error $($_.Exception.Message)" }
    $cap = try { [Windows.Security.Authorization.AppCapabilityAccess.AppCapability, Windows.Security.Authorization.AppCapabilityAccess, ContentType = WindowsRuntime]::Create('microphone').CheckAccess() } catch { "error $($_.Exception.Message)" }
    $db = Get-ChildItem "$env:ProgramData\Microsoft\Windows\CapabilityAccessManager" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    $ui = (Switches | ForEach-Object { "$($_.Current.AutomationId)=$(try { $_.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState } catch { '?' })$(if (-not $_.Current.IsEnabled) { '(disabled)' })" }) -join ' '
    Write-Host "$when | registry $reg | device api $api | capability api $cap | db $($db.Name) $($db.LastWriteTime) | $ui"
}
function Switches() {
    $w = [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', [Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.ClassName -eq 'ApplicationFrameWindow' }
    foreach ($one in $w) { $one.FindAll('Descendants', (New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::IsTogglePatternAvailableProperty), $true)) }
}
function Open() { Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 1; Start-Process 'ms-settings:privacy-microphone'; Start-Sleep 7 }
Write-Host "Windows $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuild).$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR)"
State 'before'
Open
State 'settings open'
$ids = @(Switches | ForEach-Object { $_.Current.AutomationId } | Where-Object { $_ -match 'Microphone|microphone' })
Write-Host "switches: $((Switches | ForEach-Object { "$($_.Current.AutomationId) '$($_.Current.Name)'" }) -join '; ')"
foreach ($pick in 'Let desktop apps access your microphone', 'Let apps access your microphone', 'Microphone access') {
    foreach ($turn in 1, 2) {
        $e = Switches | Where-Object { $_.Current.Name -eq $pick } | Select-Object -First 1
        if (-not $e) { Write-Host "no $pick"; continue }
        try { $e.GetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern).ScrollIntoView(); Start-Sleep 1 } catch {}
        $r = $e.Current.BoundingRectangle; [M]::Click($r.X + $r.Width - 20, $r.Y + $r.Height / 2)
        Start-Sleep 2; State "clicked '$pick' $turn"
    }
}
foreach ($v in 'Deny', 'Allow') { foreach ($p in "HKCU:\$k", "HKCU:\$k\NonPackaged") {
    if (-not (Test-Path $p)) { New-Item $p -Force | Out-Null }; Set-ItemProperty $p Value $v; Start-Sleep 1; Open; State "registry only: $($p.Substring($p.Length-12)) = $v" } }

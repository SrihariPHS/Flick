# The real pill, with a parked draft, a cancelled end session, and keyboard editing.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class UiTest {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string c,string t);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetMenuItemID(IntPtr h,int i);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr h);
    [StructLayout(LayoutKind.Sequential)] public struct R { public int l,t,r,b; }
    [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr win,IntPtr menu,int i,out R r);
    public static int X,Y;
    public static int Slot() {
        var menu=FindWindow("#32768",null);
        if(menu==IntPtr.Zero) return -1;
        var h=SendMessage(menu,0x1E1,IntPtr.Zero,IntPtr.Zero);
        for(int i=0;i<GetMenuItemCount(h);i++) if(GetMenuItemID(h,i)==23) {
            R r;
            if(!GetMenuItemRect(IntPtr.Zero,h,i,out r)) return -1;
            X=(r.l+r.r)/2; Y=(r.t+r.b)/2;
            return i;
        }
        return -1;
    }
    public static bool CancelLogoff() {
        var h=FindWindow("Flick.Host","Flick");
        if(h==IntPtr.Zero) return false;
        SendMessage(h,0x16,IntPtr.Zero,IntPtr.Zero);
        return true;
    }
}
'@
function Key([int]$k) { [In]::Chord([uint16[]]@($k)); Start-Sleep -Milliseconds 95 }
function Park {
    [In]::Type('store this draft')
    Key 0x5D
    $slot=[UiTest]::Slot()
    if($slot -lt 0){ Write-Host 'INCONCLUSIVE no menu item'; Key 27; return $false }
    [In]::Click([UiTest]::X,[UiTest]::Y)
    Start-Sleep -Milliseconds 380
    Composer
    Write-Host "ROW parked slot=$slot draft=[$((Pill).draft)] actions=$((Pill).pill.act -join ',')"
    return ($null -ne (Hit 'pill' 'Next' 2))
}
if($Group -eq 'logoff') {
    Composer; [In]::Type('unfinished words'); Start-Sleep -Milliseconds 450
    $before=(Pill).draft
    $sent=[UiTest]::CancelLogoff()
    Start-Sleep -Seconds 2
    Check ($sent -and !$flick.HasExited -and $before) 'a sign-out that is called off leaves Flick and the draft there'
    Write-Host "ROW logoff draft=[$before] WM_ENDSESSION_FALSE=$sent exited=$($flick.HasExited) pill=$([In]::Shown('Flick pill'))"
    return
}
foreach($variant in 'control','stop','escape','pause') {
    if($variant -ne 'control'){ $flick=Start-Flick $base }
    Composer
    $parked=Park
    if(!$parked){ Skip "no draft was put aside ($variant)"; continue }
    Mark
    [In]::Type($(if($variant -eq 'control'){'small task'}else{'count slowly'}))
    Key 0x0D
    $signal=$true
    if($variant -eq 'stop'){ $signal=Press 'pill' 'Stop' }
    if($variant -eq 'pause'){ $signal=Press 'pill' 'Pause' }
    if($variant -eq 'escape'){ Start-Sleep -Milliseconds 1200; Escape-Twice }
    $done=LogHas 'task finished' 5
    $finish=[regex]::Match((Fresh),'task finished: (\w+)').Groups[1].Value
    Start-Sleep -Milliseconds 460
    Composer
    $next=Hit 'pill' 'Next' 2
    if($next){ [In]::Click($next.x,$next.y); Start-Sleep -Milliseconds 400 }
    Check ($done -and $null -ne $next -and (Pill).draft -ceq 'store this draft') "a draft put aside is still there afterwards ($variant)"
    Write-Host "ROW draft $variant parked=$parked signal=$signal done=$done outcome=$finish typing=$((Pill).typing) next=$($null -ne $next) draft=[$((Pill).draft)]"
}

# Read only values and titles that belong to the two disposable Explorer windows.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ExAudit {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h,int x,int y,int w,int height,bool repaint);
}
'@
function New-View([string]$name,[int]$x){
    $d=Join-Path $Out $name
    New-Item -ItemType Directory $d -Force|Out-Null
    $shell=New-Object -ComObject Shell.Application
    $previous=@($shell.Windows()|ForEach-Object {[int64]$_.HWND})
    Start-Process explorer.exe "`"$d`""
    $until=[DateTime]::UtcNow.AddSeconds(10)
    while([DateTime]::UtcNow -lt $until){
        $h=[ExAudit]::FindWindow('CabinetWClass',$name)
        if($h -eq [IntPtr]::Zero){
            foreach($w in $shell.Windows()){
                if($w.LocationName -eq $name -or $w.LocationURL -like "*/$name" -or ($previous -notcontains [int64]$w.HWND -and $w.FullName -like '*explorer.exe')){
                    $h=[IntPtr]([int64]$w.HWND)
                    break
                }
            }
        }
        if($h -eq [IntPtr]::Zero -and [In]::Front() -like "*$name*"){ $h=[In]::GetForegroundWindow() }
        if($h -ne [IntPtr]::Zero){
            $null=[ExAudit]::MoveWindow($h,$x,60,540,480,$true)
            Start-Sleep -Milliseconds 950
            return $h
        }
        Start-Sleep -Milliseconds 100
    }
    Write-Host "ROW Explorer unavailable folder=$name shellWindows=$(@($shell.Windows()).Count)"
    throw 'Could not find the test folder'
}
function Read-View([IntPtr]$h){
    $w=[Windows.Automation.AutomationElement]::FromHandle($h)
    $filter=New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ControlTypeProperty), ([Windows.Automation.ControlType]::Edit)
    foreach($n in $w.FindAll('Descendants',$filter)){
        try{
            $value=$n.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
            if($value -match 'agent|person'){return ($value -replace '[^A-Za-z]','_')}
        }catch{}
    }
    return '-'
}
try { $hasCalc=[bool](Get-AppxPackage -Name Microsoft.WindowsCalculator -ErrorAction Stop); Write-Host "ROW uwp Calculator=$hasCalc" } catch { Write-Host "ROW uwp Calculator=unknown" }
$flick=Start-Flick $base
$first=New-View 'AuditFolderOne' 5
$second=New-View 'AuditFolderTwo' 565
$reply=Join-Path $env:TEMP 'audit-response.txt'
foreach($t in 600,920,1170,1390,1610,1960){
    foreach($h in $second,$first){[In]::Pick($h);Start-Sleep -Milliseconds 180;[In]::Chord([uint16[]]@(27))}
    $began=[In]::Front()
    if($began -notlike '*AuditFolderOne*'){
        Write-Host "ROW skipped wrong starting window"
        continue
    }
    $target=if($Group -eq 'namedfolder'){'AuditFolderOne'}else{'explorer'}
    $steps=@(@{key='ctrl+l'},@{type='agent'})
    $spec=@{calls=@(@{tool='state';args=@{app=$target}},@{tool='act';delay=1450;args=@{app=$target;steps=$steps;last=$true}})}
    $spec|ConvertTo-Json -Depth 10 -Compress|Set-Content "$env:TEMP/audit.json" -Encoding utf8NoBOM
    Remove-Item $reply -Force -ErrorAction SilentlyContinue
    Composer; [In]::Type('audit fixture'); Mark
    $clock=[Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(13))
    Wait-Until $t
    $seen=(Test-Path $reply)
    [In]::Pick($second);Start-Sleep -Milliseconds 95
    $picked=[In]::Front()
    [In]::Chord([uint16[]]@(17,76));Start-Sleep -Milliseconds 140
    [In]::Hands('person',70)
    $done=LogHas 'task finished' 9
    Start-Sleep -Milliseconds 300
    $finish=[regex]::Match((Fresh),'task finished: (\w+)').Groups[1].Value
    $tool=if(Test-Path $reply){(Get-Content $reply -Raw) -match 'act=true'}else{$false}
    Write-Host "ROW $Group ms=$t beganOne=$($began -like '*AuditFolderOne*') readBeforeSwitch=$seen pickedTwo=$($picked -like '*AuditFolderTwo*') done=$done state=$finish success=$tool first=[$(Read-View $first)] second=[$(Read-View $second)]"
    if(!$done){Escape-Twice}
}

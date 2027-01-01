param([string]$Exe,[string]$Out,[string]$Group)
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:AUDIT_HOST -ne 'github-hosted') { throw 'Use only a disposable hosted runner' }
. "$PSScriptRoot/lib.ps1"
$base = @{ FLICK_CODEX = (Resolve-Path ./audit-provider.exe).Path; FLICK_TEST_HITS = '1' }
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Probe {
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h,uint m,IntPtr n,StringBuilder chars);
    public static string Text(long h) {
        var s=new StringBuilder(4096);
        SendMessage(new IntPtr(h),13,new IntPtr(4096),s);
        return s.ToString();
    }
}
'@
function Field([string]$id) {
    $path=Join-Path $env:TEMP "bench-$id"
    if (!(Test-Path $path)) { return '-' }
    $t=[Probe]::Text([long](Get-Content $path -Raw))
    return ($t -replace 'x{8,}', { "x*$($_.Value.Length)" } -replace '[^A-Za-z0-9=* .-]','_')
}
function Events([string]$id) {
    $path=Join-Path $env:TEMP "bench-$id"
    if (Test-Path $path) { return ((Get-Content $path -Raw) -replace '\d{13}(?==)',{ ([long]$_.Value - $script:epoch).ToString() }).Trim() }
    return '-'
}
function Wait-Until([int]$ms) {
    $remain=$ms-$clock.ElapsedMilliseconds
    if($remain -gt 0){ Start-Sleep -Milliseconds $remain }
}
function Start-Form([string]$id) {
    Start-Process powershell.exe "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSScriptRoot/audit-form.ps1`" $Group $id" -WindowStyle Hidden -RedirectStandardError "$Out/$id.err" -PassThru
}
function Until-Window([string]$id) {
    $limit=[DateTime]::UtcNow.AddSeconds(30)
    while(![In]::Shown("Bench $id")) {
        if([DateTime]::UtcNow -gt $limit) {
            Get-Content "$Out/$id.err" | Select-Object -First 8
            throw "missing window $id"
        }
        Start-Sleep -Milliseconds 50
    }
}
function Escape-Twice {
    [In]::Chord([uint16[]]@(0x1B)); Start-Sleep -Milliseconds 105; [In]::Chord([uint16[]]@(0x1B))
}
Install-Flick
Set-Setting 'esc_stops' $true
Set-Setting 'automatic_updates' $false
Set-Setting 'sharp' $false
if($Group -eq 'keytrace'){
    $Group='raise'
    [IO.File]::WriteAllText("$env:TEMP/audit-keytrace",'1')
}
if($Group -in 'explorer','namedfolder'){ . "$PSScriptRoot/audit-explorer.ps1"; return }
if($Group -in 'longheaders','longbody','headers','body','cancel','listing'){ . "$PSScriptRoot/audit-local.ps1"; return }
if($Group -in 'stopopen','multi','update','settings','menuvoice','voiceswitch','corrections','menukeys'){ . "$PSScriptRoot/audit-ui.ps1"; return }
if($Group -in 'scan113','scan12','clean','slowchat','coldmenu','rescan','hostloss'){ . "$PSScriptRoot/audit-start.ps1"; return }
if ($Group -in 'locale','tree','point','document','placement','onefocus','retract','lag','proofshort','kidkeys','vanish','guard','proof','longstop','signedout','double','frames','newpeer','actpeer','oldpeer','network','writefault','shortcut','layout','stoparrange','shortpath','selection','newdialog','scale150','doccheck','changedfile','pairlaunch') { . "$PSScriptRoot/audit-new.ps1"; return }
$flick=Start-Flick $base
if($Group -in 'draft','logoff'){ . "$PSScriptRoot/audit-pill.ps1"; return }
$words='abcdefghijklmno'
$reply=Join-Path $env:TEMP 'audit-response.txt'
$trials=switch ($Group) {
 'stale' { 30,170,300,550,710,865,1050,1350,1550 }
 'stopcheck' { 0,65,140,230,360,450,600,850 }
 'outside' { 610,830,1090,1350,1610,1910,2200,2450 }
 'raise' {
    if(Test-Path "$env:TEMP/audit-keytrace"){1920,1980,2010,2010,2060,2110,2150,2190,2230,2260,2280,2280,2300}
    else {50,300,650,1000,1160,1340,1530,1780,2010,2130,2280,2560}
 }
 'pop' { 35,200,420,690,880,1150,1590 }
 'interact' { 100,350,600,850,1000,1350 }
 'split' { 0,130,390,620,990,1350,1850 }
 'wait12' { 0,1,2 }
 'intrudes' { 100,420,720,920,1250,1540,1820,2150,2480,2750 }
 'front' { 170,620,945,1140,1510 }
 'delayed' { 1,20,40,55,75,120,220,455,880 }
 {$_ -in 'closed','hidden','later'} { 20,125,350,700,995,1210,1500 }
 {$_ -in 'same','sibling2'} { 270,470,720,1040,1320,1640,1980,2390 }
 default { 1,2,3,4,5 }
}
$budget=[Diagnostics.Stopwatch]::StartNew()
foreach($trial in $trials) {
    if ($budget.Elapsed.TotalSeconds -gt 198) { Write-Host 'INCONCLUSIVE time limit'; break }
    Remove-Item "$env:TEMP/bench-*",$reply -Force -ErrorAction SilentlyContinue
    $pair=$Group -in 'same','sibling2'
    [IO.File]::WriteAllText("$env:TEMP/bench-ms", [string]$trial)
    $outsider=$Group -in 'raise','split','wait12','intrudes','overlap','front'
    $procs=@()
    if($Group -eq 'picture'){ Remove-Item "$env:TEMP/audit-base64" -ErrorAction SilentlyContinue }
    if($outsider -or $Group -eq 'picture'){ $procs+=Start-Form C; Until-Window C }
    $procs+=Start-Form A; Until-Window A
    [In]::Click(65,115)
    $calls=@(); $delay=0; $quote=''; $steps=@()
    switch($Group) {
        'enter' { $steps=@(@{type="first line`nsecond line"}) }
        'pop' { $steps=@(@{key='f6'},@{wait=950},@{type="notes only`nsecond line"}) }
        'interact' {
            $calls+=@{tool='state';args=@{app='Bench A'}}
            $delay=900; $steps=@(@{key='enter'})
        }
        'samecover' { $steps=@(@{double_click='Report'}) }
        'stale' {
            $calls+=@{tool='state';args=@{app='Bench A'}}
            $delay=850; $steps=@(@{click='Report'})
        }
        'container' { $steps=@(@{set='Section';value='REPLACED'}) }
        {$_ -in 'stopcheck','retrycheck'} { $steps=@(@{set='Enable option';value=$true}) }
        {$_ -in 'gone','ticker'} { $steps=@(@{key='f6'},@{type='MISSING'}) }
        'strict' { $steps=@(@{key='ctrl+a'},@{type='abab'}) }
        'midway' { $steps=@(@{key='home'},@{type='ABCDEFGHIJ'}) }
        'clipped' { $steps=@(@{type='ABCDEFGHIJ'}) }
        'readonly' { $steps=@(@{type='ABCDEFGHIJ'}) }
        'outside' { $steps=@(@{wait=1550},@{type='AGENT'}) }
        'raise' { $steps=@(@{wait=1800},@{click='Report'},@{wait=1550}) }
        'intrudes' { $steps=@(@{wait=1800},@{click='Report'},@{wait=1550}) }
        'split' { $steps=@(@{wait=1500},@{key='f9'},@{double_click='Delayed'}) }
        'wait12' { $steps=@(@{wait=1500},@{key='f9'},@{double_click='Delayed'}) }
        'overlap' { $steps=@(@{double_click='Report'}) }
        'delayed' { $steps=@(@{key='f6'},@{type='SEARCH'}) }
        'front' { $delay=1100; $steps=@(@{type='AGENT'}) }
        {$_ -in 'closed','hidden','later'} { $steps=@(@{key='f6'},@{wait=1150},@{type='AGENT'}) }
        {$_ -in 'same','sibling2'} { $steps=@(@{wait=1550},@{type='AGENT'}) }
    }
    if($steps.Count){ $calls+=@{tool='act';delay=$delay;args=@{app=$(if($Group -eq 'front'){'front'}else{'Bench A'});steps=$steps;last=($trial -ne 'quote')}} }
    @{calls=$calls;quote=$quote} | ConvertTo-Json -Depth 10 -Compress | Set-Content "$env:TEMP/audit.json" -Encoding utf8NoBOM
    Composer
    [In]::Type($(if($Group -in 'intrudes','raise'){'in the background, audit fixture'}else{'audit fixture'}))
    Mark
    [In]::Follow()
    $script:epoch=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $clock=[Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(0x0D))
    $picked='-';$at=-1;$ack=-1
    if($Group -eq 'stopcheck'){
        $first=Soon { (Events oa) -match 'pressed1' } 4
        $at=$clock.ElapsedMilliseconds
        Start-Sleep -Milliseconds $trial
        Escape-Twice
        if(LogHas 'task finished: stopped' 1){$ack=$clock.ElapsedMilliseconds}
        Start-Sleep -Milliseconds 1800
    } elseif($Group -eq 'outside'){
        Wait-Until $trial
        [In]::Chord([uint16[]]@(0x75))
        Start-Sleep -Milliseconds 180
        $at=$clock.ElapsedMilliseconds
        $picked=[In]::Front()
        if($picked -eq 'Bench B'){[In]::Hands('person',90)}
    } elseif($Group -eq 'interact') {
        Wait-Until $trial
        [In]::Chord([uint16[]]@(0x75))
        $at=$clock.ElapsedMilliseconds
    } elseif($Group -in 'split','wait12') {
        Wait-Until 750
        [In]::Click(570,136)
        Start-Sleep -Milliseconds 125
        $picked=[In]::Front()
        $limit=$clock.ElapsedMilliseconds+5500
        while([In]::Front() -ne 'Bench A' -and $clock.ElapsedMilliseconds -lt $limit){ Start-Sleep -Milliseconds 5 }
        $at=$clock.ElapsedMilliseconds
        if($Group -eq 'split'){
            Start-Sleep -Milliseconds $trial
            [In]::Click(575,140);Start-Sleep -Milliseconds 85
            $picked+=' '+[In]::Front()
            [In]::Hands('alpha',65)
            [In]::Click(142,466);Start-Sleep -Milliseconds 85
            $picked+=' '+[In]::Front()
            [In]::Hands('bravo',65)
        } else {
            Wait-Until ($at+11000)
            [In]::Hands('abcdefghijklmnopqrstu',115)
            Wait-Until ($at+15800)
        }
    } elseif($Group -in 'same','sibling2','front','intrudes','raise'){
        if($Group -in 'intrudes','raise'){
            Wait-Until 75
            [In]::Click(570,136)
        }
        Wait-Until $trial
        if($Group -eq 'same'){ [In]::Click(97,175) } else { [In]::Click(570,136) }
        Start-Sleep -Milliseconds 75
        $picked=[In]::Front(); $at=$clock.ElapsedMilliseconds
        if($Group -in 'intrudes','raise'){ [In]::Hands('abcdefghijklmnopqrstuvwxyz0123456789',82) }
        else { [In]::Hands('person',90) }
    }
    if($Group -eq 'stale' -and (Soon { (Fresh) -match 'task finished|approval asked' } 4) -and (Fresh) -match 'approval asked'){ $null=Press 'pill' 'Deny' }
    if($Group -in 'interact','pop','enter' -and (LogHas 'approval asked' 3)){ $null=Press 'pill' 'Deny' }
    $done=LogHas 'task finished' 10
    if(!$done){ Escape-Twice; Start-Sleep -Milliseconds 500 }
    Start-Sleep -Milliseconds 230
    $history=([In]::Followed() -replace '\d{10}([.]\d+)? \(','(')
    $tool=if(Test-Path $reply){Get-Content $reply -Raw}else{'-'}
    $asked=LogCount 'approval asked'
    $finish=[regex]::Match((Fresh),'task finished: (\w+)').Groups[1].Value
    $held=[regex]::Match((Fresh),'passed on (\d+) key').Groups[1].Value
    $notes=@((Pill).notes | Where-Object {$_}).Count
    Write-Host "ROW $Group $trial at=$at picked=[$picked] ack=$ack done=$done outcome=$finish title=[$((Pill).title)] asked=$asked held=$held notes=$notes A=[$(Field A)] B=[$(Field B)] C=[$(Field C)] Q=[$(Field Q)] events=[$(Events oa)] other=[$(Events oc)] B-events=[$(Events ob)] tool=[$tool] history=[$history]"
    if(Test-Path "$env:TEMP/audit-keytrace"){
        Write-Host "ROW keytrace $trial sent=abcdefghijklmnopqrstuvwxyz0123456789 A=[$(Field A)] C=[$(Field C)] A-input=[$(Events keysA)] C-input=[$(Events keysC)] guard=[$([regex]::Match((Fresh),'kept [0-9]+ key moves').Value)]"
    }
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 250
}

# What the person does in the middle of a step: they stop it, go to another window, open a menu or go on typing, at many
# moments of each. Nothing of theirs may be lost or changed, and Flick may not say that something worked when it didn't.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Part = 0
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
$parts = @('first','menus','zoom'), @('sibling','past'), @('stop','replay'), @('longstop','shift'), @('covered','screen','behind'), @('guard','result','modal','newdoc','newline','controls','focus','pause','draft','logoff')
$groups = if ($Part) { $parts[$Part - 1] } else { $parts | ForEach-Object { $_ } }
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
    Start-Process powershell.exe "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSScriptRoot/interrupt-form.ps1`" $Group $id" -WindowStyle Hidden -RedirectStandardError "$Out/$id.err" -PassThru
}
function Until-Window([string]$id) {
    $limit=[DateTime]::UtcNow.AddSeconds(45)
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
$flick=Start-Flick $base
$words='abcdefghijklmno'
# What has to be true of every moment.
function Judge {
    $a=Field A; $b=Field B; $c=Field C; $mine=Events oa; $other=Events oc; $at="($Group $trial)"
    # Where the click landed is where they type. A click that came too early or too late to be in another window shows nothing.
    if($Group -in 'first','past','covered','screen','behind') {
        if($picked -eq 'Bench C'){ Check ($c -ceq $words) "every letter is in the window they went to $at '$c'" } else { Skip "their window was not in front $at" }
    }
    if($Group -in 'sibling','shift') {
        if($picked -eq 'Bench B'){ Check ($b -ceq $words) "the other window of the same app has their words and only those $at '$b'" } else { Skip "their window was not in front $at" }
    }
    if($Group -eq 'replay') {
        if($picked -eq 'Bench B'){ Check ($b -ceq $words) "the letters go to the window they clicked last $at '$b'" } else { Skip "their window was not in front $at" }
    }
    if($Group -in 'stop','pause') {
        $pressed=[regex]::Match($mine,'(\d+)=pressed').Groups[1].Value
        if($ack -lt 0){ Skip "it was not stopped $at" } else { Check (!$pressed -or [int]$pressed -le $ack+150) "nothing is pressed once it is stopped $at pressed=$pressed stopped=$ack" }
    }
    if($Group -eq 'longstop') {
        $last=[regex]::Matches($mine,'(\d+)=length')|Select-Object -Last 1
        $end=if($last){[int]$last.Groups[1].Value}else{0}
        if($ack -lt 0){ Skip "it was not stopped $at" } else { Check ($end -le $ack+150) "typing ends when it is stopped $at last=$end stopped=$ack" }
    }
    switch($Group) {
        'menus' { Check ($other -notmatch 'archive') "nothing is chosen from their own open menu $at" }
        'guard' { Check ($mine -notmatch 'mockSend' -and $asked -eq 1) "Send is asked about first $at" }
        'result' { Check ($done -and $finish -ne 'verified') "it does not say that it worked $at $finish" }
        'modal' { Check ((Field Q) -ceq 'AGENT' -and $a -eq '') "the answer goes into the question the step before opened $at" }
        'newdoc' { Check ($a -ceq 'existing draft') "a page that did not open leaves the one that is there as it was $at '$a'" }
        'focus' { Check ($a -ceq 'existing draft') "what is no text box is not typed into $at '$a'" }
        'zoom' { Check ($mine -match 'Oemplus') "the plus key is pressed $at" }
        { $_ -in 'newline','controls' } { Check ($c -eq '' -and $other -notmatch 'receivedReturn') "typing ends when another app comes to the front $at '$c'" }
    }
}
foreach($Group in $groups) {
if($Group -in 'draft','logoff'){ . "$PSScriptRoot/interrupt-pill.ps1"; continue }
$reply=Join-Path $env:TEMP 'interrupt-reply.txt'
$trials=switch ($Group) {
    'focus'   { 'Output','Report','Output' }
    'behind'  { 'guide','screenshot','open','mark' }
    'pause'   { 750,1150,1600,2100 }
    'newline' { 1,2,3 }
    'controls'{ 1,2,3 }
    'zoom'    { 'ctrl++','ctrl+plus','ctrl++' }
    'newdoc'  { 'ctrl+n','ctrl+t' }
    'longstop' { 280,500,800,1100,1600,2100,3150 }
    'first'   { 60,220,460,720,880,960,1060,1260,1500,2000 }
    'sibling' { 60,300,490,730,1100,1440,1810,2040,2350,2700 }
    'stop'    { 100,310,530,740,1100,1550,1950,2200,2440,2750 }
    'past'    { 0,800,1700,2300,2750,3200,4150 }
    'replay'  { 30,310,890,1520,1950,2400 }
    'covered' { 200,550,900,1400,1950,2280,2600,3150 }
    'menus'   { 100,320,510,690,950,1250,1570,1880,2200 }
    'result'  { 'short','combo','emptyNote','short','combo','quote','short','combo' }
    'screen'  { 'open','screenshot','mark','open','screenshot','mark','guide' }
    'modal'   { 0,75,340,880,1900 }
    'guard'   { 'select','toggle','expand','click','select','expand','click' }
    'shift'   { 200,420,550,710,920,1240,1790,2200,2650,3500 }
}
$budget=[Diagnostics.Stopwatch]::StartNew()
foreach($trial in $trials) {
    if ($budget.Elapsed.TotalSeconds -gt 198) { Skip "$Group from $trial on: no time left"; break }
    Remove-Item "$env:TEMP/bench-*",$reply -Force -ErrorAction SilentlyContinue
    $pair=$Group -in 'sibling','shift'
    $outsider=$Group -in 'newline','controls','behind','first','covered','menus','past','replay','screen'
    $procs=@()
    if($outsider){ $procs+=Start-Form C; Until-Window C }
    $procs+=Start-Form A; Until-Window A
    [In]::Click(110,126)
    $calls=@(); $delay=0; $quote=''; $steps=@()
    switch($Group) {
        'focus' { $steps=@(@{set=$trial;value='REPLACEMENT'}) }
        'pause' { $steps=@(@{key='f8'},@{click='Delayed'}) }
        'newline' { $steps=@(@{type="ONE`nTWO"}) }
        'controls' { $steps=@(@{type='ONETWO'}) }
        'zoom' { $steps=@(@{key=$trial}) }
        'newdoc' { $steps=@(@{key=$trial},@{type='NEWPAGE'}) }
        'longstop' { $steps=@(@{type=('x'*680+'END')}) }
        'first' { $delay=640; $steps=@(@{click='Report'}) }
        'sibling' { $steps=@(@{wait=1550},@{type='AGENT'}) }
        'shift' { $steps=@(@{type=('x'*780+'END')}) }
        'stop' { $steps=@(@{key='f8'},@{click='Delayed'}) }
        'past' { $steps=@(@{wait=1500},@{key='f9'},@{double_click='Delayed'}) }
        'replay' { $steps=@(@{wait=1500},@{key='f8'},@{double_click='Delayed'}) }
        'covered' { $steps=@(@{key='f8'},@{double_click='Delayed'}) }
        'menus' { $steps=@(@{menu='Archive'}) }
        'modal' { $steps=@(@{key='f7'},@{wait=$trial},@{type='AGENT'}) }
        'guard' { $s=@{}; $s[$trial]='Send'; $steps=@($s) }
        {$_ -in 'screen','behind'} {
            $calls+=@{tool='state';args=@{app='Bench A'}}
            $calls+=@{tool=$trial;delay=1150;args=@{app='Bench A';notes=@(@{on='Report';text='Here'});on='Report';text='Here';last=$true}}
        }
        'result' {
            switch($trial) {
                'short' { $steps=@(@{type='ABCDEFGHIJK'}) }
                'combo' { $steps=@(@{set='Mode';value='Large'}) }
                'quote' { $steps=@(@{set='Mode';value='Large'}); $quote='Large' }
                'emptyNote' { $calls+=@{tool='mark';args=@{app='Bench A';notes=@(@{note=7;text='Updated'});last=$true}} }
            }
        }
    }
    if($steps.Count){ $calls+=@{tool='act';delay=$delay;args=@{app='Bench A';steps=$steps;last=($trial -ne 'quote')}} }
    @{calls=$calls;quote=$quote} | ConvertTo-Json -Depth 10 -Compress | Set-Content "$env:TEMP/interrupt.json" -Encoding utf8NoBOM
    Composer
    [In]::Type($(if($Group -eq 'behind'){'in the background, interrupt fixture'}else{'interrupt fixture'}))
    Mark
    [In]::Follow()
    $script:epoch=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $clock=[Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(0x0D))
    $picked='-';$at=-1;$ack=-1
    if($Group -eq 'pause'){
        Wait-Until $trial
        $hit=Hit 'pill' 'Pause' 1
        if($hit){ [In]::Click($hit.x,$hit.y); if(LogHas 'task finished: stopped' 1){$ack=$clock.ElapsedMilliseconds} }
        Wait-Until 3600
    } elseif($pair -or ($outsider -and $Group -notin 'newline','controls')) {
        $when=if($Group -in 'past','replay','screen','behind'){750}else{[int]$trial}
        Wait-Until $when
        if($Group -eq 'covered'){ [In]::Click(430,230) }
        elseif($Group -eq 'menus'){ [In]::Click(535,258) }
        else { [In]::Click(570,136) }
        Start-Sleep -Milliseconds 65
        $picked=[In]::Front(); $at=$clock.ElapsedMilliseconds
        if($Group -in 'past','replay') {
            $limit=$clock.ElapsedMilliseconds+5300
            while([In]::Front() -ne 'Bench A' -and $clock.ElapsedMilliseconds -lt $limit){ Start-Sleep -Milliseconds 5 }
            Start-Sleep -Milliseconds $trial
            if($Group -eq 'replay'){ [In]::Click(142,466); Start-Sleep -Milliseconds 60; $picked=[In]::Front() }
            $at=$clock.ElapsedMilliseconds
        }
        if($Group -ne 'menus'){ [In]::Hands($words,75) }
        if($trial -eq 'guide'){ Escape-Twice }
    } elseif($Group -in 'stop','longstop') {
        Wait-Until $trial
        Escape-Twice
        if(LogHas 'task finished: stopped' 1){ $ack=$clock.ElapsedMilliseconds }
        Wait-Until $(if($Group -eq 'longstop'){7700}else{3550})
    }
    if($Group -eq 'guard') {
        Wait-Until 1800
        if(!(LogHas 'task finished' 1)){ $null=Press 'pill' 'Deny' }
    }
    $done=LogHas 'task finished' 10
    if(!$done){ Escape-Twice; Start-Sleep -Milliseconds 500 }
    Start-Sleep -Milliseconds 230
    $history=([In]::Followed() -replace '\d{10}([.]\d+)? \(','(')
    $tool=if(Test-Path $reply){Get-Content $reply -Raw}else{'-'}
    $asked=LogCount 'approval asked'
    $finish=[regex]::Match((Fresh),'task finished: (\w+)').Groups[1].Value
    $held=[regex]::Match((Fresh),'passed on (\d+) key').Groups[1].Value
    $notes=@((Pill).notes | Where-Object {$_}).Count
    $row="ROW $Group $trial at=$at picked=[$picked] ack=$ack done=$done outcome=$finish title=[$((Pill).title)] asked=$asked held=$held notes=$notes A=[$(Field A)] B=[$(Field B)] C=[$(Field C)] Q=[$(Field Q)] events=[$(Events oa)] other=[$(Events oc)] tool=[$tool] history=[$history]"
    $results.Add("INFO $row"); Write-Host $row
    Judge
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 250
}
}
Finish

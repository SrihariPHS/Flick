function Send-Audit([string]$text) {
    Composer
    [In]::Type($text)
    [In]::Chord([uint16[]]@(13))
}
function Test-Task([string]$task) {
    return @(Get-ChildItem "$env:TEMP/turn-audit-*" -ErrorAction SilentlyContinue | Where-Object { (Get-Content $_.FullName -Raw) -match $task }).Count
}
function Hot([int]$key) { [In]::Chord([uint16[]]@(17,$key)); Start-Sleep -Milliseconds 750 }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class UIProbe {
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,string title);
 [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
 public static bool Menu(){return FindWindow("#32768",null)!=IntPtr.Zero;}
 public static void Tray(){PostMessage(FindWindow("Flick.Host","Flick"),0x8002,IntPtr.Zero,new IntPtr(0x0205));}
}
'@
if($Group -eq 'stopopen'){
    [IO.File]::WriteAllText("$env:TEMP/bench-ms", "1")
    $a=Start-Form A; Until-Window A
    foreach($moment in -1,0,600,1050,2000,-1) {
        Remove-Item "$env:TEMP/bench-oa","$env:TEMP/audit-response.txt" -Force -ErrorAction SilentlyContinue
        $flick=Start-Flick ($base+@{FLICK_TEST_TRANSCRIPT='stop'; FLICK_TEST_GAP='4000'})
        @{calls=@(@{tool='act';delay=4550;args=@{app='Bench A';steps=@(@{click='Report'});last=$true}})} | ConvertTo-Json -Depth 10 -Compress | Set-Content "$env:TEMP/audit.json" -Encoding utf8NoBOM
        [In]::Click(65,115); Start-Sleep -Milliseconds 220
        Mark; Send-Audit 'in the background, audit fixture'; Start-Sleep -Milliseconds 650; $script:epoch=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); CallKey
        Start-Sleep -Milliseconds ([Math]::Max(0,$moment))
        if($moment -ne -1){[UIProbe]::Tray()}
        Start-Sleep -Milliseconds 4750
        $was=[UIProbe]::Menu()
        $stop=LogCount 'task finished: stopped'; $heard=LogCount 'speech: stop'
        $ran=Events oa
        [In]::Chord([uint16[]]@(27));Start-Sleep -Milliseconds 900
        Write-Host "ROW stopopen t=$moment menu=$was action=[$ran] heardBefore=$heard stopBefore=$stop heardAfter=$(LogCount 'speech: stop') stopAfter=$(LogCount 'task finished: stopped') verified=$(LogCount 'task finished: verified')"
    }
    return
}
if($Group -eq 'multi'){
    foreach($delay in 0,250,900,1600,2350){
        Remove-Item "$env:TEMP/turn-audit-*" -Force -ErrorAction SilentlyContinue
        $flick=Start-Flick ($base + @{FLICK_TEST_SCAN="$delay"})
        Mark; Send-Audit 'have another flick count'
        $created=LogHas 'new Flick, 2 in the row' 6
        Start-Sleep -Milliseconds ($delay+1250)
        $init=Pill
        Composer; Hot 50
        $now=Pill
        Write-Host "ROW multi scan=$delay created=$created count=$($init.flicks) origin=[$($init.words)] taskCalls=$(Test-Task 'count slowly') selected=$($now.place) draft=[$($now.draft)] status=$($now.phase) stopButton=$($now.pill.act -contains 'Stop')"
    }
    Send-Audit 'count slowly'
    Start-Sleep -Milliseconds 1300
    Write-Host "ROW multi afterExplicitSend taskCalls=$(Test-Task 'count slowly') status=$((Pill).phase)"
    return
}
if($Group -eq 'update'){
    foreach($variant in 'draft','elsewhere','call','busy','draft2') {
        $flick=Start-Flick ($base+@{FLICK_TEST_TRANSCRIPT='what is two and two'; FLICK_TEST_SETTLE='10000'})
        Composer; [In]::Type('unsent content'); Start-Sleep -Milliseconds 350
        $draft=(Pill).draft
        if($variant -eq 'elsewhere'){
            Hot 84
            Write-Host "ROW switched count=$((Pill).flicks) place=$((Pill).place)"
            Hot 49
            Write-Host "ROW returned count=$((Pill).flicks) place=$((Pill).place) draft=[$((Pill).draft)]"
            Hot 50
            Write-Host "ROW other count=$((Pill).flicks) place=$((Pill).place) draft=[$((Pill).draft)]"
        }
        if($variant -eq 'call'){CallKey}
        if($variant -eq 'busy'){ [In]::Chord([uint16[]]@(17,65)); [In]::Type('count slowly'); [In]::Chord([uint16[]]@(13));Start-Sleep -Milliseconds 700 }
        $phase=(Pill).phase
        $code=Run-Exe $Exe @('--quiet') $quietNoLaunch
        $dead=$flick.HasExited
        $after='-'
        if($dead){$flick=Start-Flick $base; Composer; $after=(Pill).draft}
        Write-Host "ROW update $variant unsent=[$draft] phase=[$phase] code=$code exited=$dead restored=[$after]"
        if(!$flick.HasExited){ $flick.Kill(); $null=$flick.WaitForExit(3000) }
        Remove-Item "$installDir/Flick.pending.*" -Force -ErrorAction SilentlyContinue
    }
    return
}
if($Group -eq 'settings'){
    foreach($ms in 0,40,110,235,480,900,1600) {
        Set-Setting 'esc_stops' $false
        $flick=Start-Flick $base @('--settings')
        $toggle=Hit 'settings' 'Option(416)' 5
        if(!$toggle){Write-Host "ROW settings ms=$ms noToggle"; continue}
        $held=[IO.File]::Open($settingsFile,'Open','Read','ReadWrite')
        [In]::Click($toggle.x,$toggle.y)
        Start-Sleep -Milliseconds $ms
        $held.Dispose()
        Start-Sleep -Milliseconds 900
        $disk=(Get-Content $settingsFile -Raw | ConvertFrom-Json).esc_stops
        $tmp=[IO.Path]::ChangeExtension($settingsFile,'json.tmp')
        $waiting=if(Test-Path $tmp){(Get-Content $tmp -Raw|ConvertFrom-Json).esc_stops}else{'-'}
        $flick.Kill(); $null=$flick.WaitForExit(4000)
        $flick=Start-Flick $base
        Mark; Send-Audit 'count slowly'; Start-Sleep -Milliseconds 1100; Escape-Twice
        $ok=LogHas 'task finished: stopped' 2
        Write-Host "ROW settings ms=$ms disk=$disk waiting=$waiting afterRestartEscStopped=$ok"
        $flick.Kill(); $null=$flick.WaitForExit(4000)
    }
    return
}
if($Group -eq 'menuvoice'){
    foreach($moment in -1,0,600,1200,1850) {
        $flick=Start-Flick ($base+@{FLICK_TEST_TRANSCRIPT='stop'; FLICK_TEST_GAP='4000'})
        Send-Audit 'count slowly'; Start-Sleep -Milliseconds 950; Mark
        CallKey; Start-Sleep -Milliseconds ([Math]::Max(0,$moment))
        if($moment -ne -1){[UIProbe]::Tray()}
        Start-Sleep -Milliseconds 3400
        $was=[UIProbe]::Menu()
        $stop=LogCount 'task finished: stopped'
        $heard=LogCount 'speech: stop'
        [In]::Chord([uint16[]]@(27));Start-Sleep -Milliseconds 850
        Write-Host "ROW menuvoice t=$moment menu=$was heardBefore=$heard stopBefore=$stop heardAfter=$(LogCount 'speech: stop') stopAfter=$(LogCount 'task finished: stopped')"
    }
    return
}
if($Group -eq 'voiceswitch'){
    foreach($moment in 0,800,1600,2300,2950,3500){
        $flick=Start-Flick ($base+@{FLICK_TEST_TRANSCRIPT='what is two and two'; FLICK_TEST_TRANSCRIPT_RESUME='what time is it'; FLICK_TEST_LATE='open notepad'; FLICK_TEST_SETTLE='1000'})
        Mark; CallKey; Start-Sleep -Milliseconds $moment
        $hit=Hit 'row' 'NewFlick' 1
        if($hit){[In]::Click($hit.x,$hit.y)}else{CallKey}
        Start-Sleep -Milliseconds 1300
        Write-Host "ROW voiceswitch moment=$moment switched=$($null -ne $hit) flicks=$((Pill).flicks) stale=$(LogCount 'speech ignored: stale session') requests=$(LogCount 'speech: request') opened=$([bool](Get-Process notepad -ErrorAction SilentlyContinue))"
    }
    return
}
if($Group -eq 'corrections'){
    foreach($ms in 0,150,350,600,950,1800){
        Remove-Item "$env:TEMP/turn-audit-*" -Force -ErrorAction SilentlyContinue
        $flick=Start-Flick ($base+@{ FLICK_TEST_REJECT='1' })
        Mark;Send-Audit 'slowly test';Start-Sleep -Milliseconds 850
        Send-Audit 'first correction';Start-Sleep -Milliseconds $ms
        Send-Audit 'second correction';Start-Sleep -Milliseconds 4100
        Escape-Twice; Start-Sleep -Milliseconds 850
        Write-Host "ROW corrections ms=$ms first=$(Test-Task 'first correction') second=$(Test-Task 'second correction') stopped=$(LogCount 'task finished: stopped') draft=[$((Pill).draft)] words=[$((Pill).words)]"
    }
    return
}
if($Group -eq 'menukeys'){
    foreach($delay in 50,160,320,700,950) {
        $flick=Start-Flick $base
        Mark; Send-Audit 'count slowly';Start-Sleep -Milliseconds 850
        [UIProbe]::Tray(); Start-Sleep -Milliseconds 420
        $menu=[UIProbe]::Menu()
        [In]::Chord([uint16[]]@(17,18,39)); Start-Sleep -Milliseconds $delay
        $at=[In]::Front()
        Escape-Twice;Start-Sleep -Milliseconds 1100
        Write-Host "ROW menukeys delay=$delay menu=$menu afterHotkey=[$at] escaped=$(![UIProbe]::Menu()) stopped=$(LogCount 'task finished: stopped')"
    }
}

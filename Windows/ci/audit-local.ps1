Set-Setting 'provider' 'server'; Set-Setting 'model' 'house/model'
Set-Setting 'server_url' 'http://127.0.0.1:8099/v1'; Set-Setting 'own_server' 'http://127.0.0.1:8099/v1'
function Describe {
    $loglines = (Get-Content "$Out/clock" -ErrorAction SilentlyContinue) -join ','
    $p=Pill
    $reply=($p.words -replace '[^a-zA-Z ._]','').Substring(0,[Math]::Min(120,($p.words -replace '[^a-zA-Z ._]','').Length))
    Write-Host "ROW $Group delay=$delay seconds=$([Math]::Round($clock.Elapsed.TotalSeconds,2)) phase=[$($p.phase)] reply=[$reply] failed=$(LogCount 'task failed') answered=$(LogCount 'task finished: answer') stopped=$(LogCount 'task finished: stopped') server=[$loglines]"
}
$times=switch($Group){
    'headers' {0,3,15.5,26,39}
    'listing' {0,1,2.7,4}
    'body' {0,3,18,40}
    'cancel' {45,45,45}
    default {126}
}
$i=0
foreach($delay in $times){
    $i++
    $t1=if($Group -in 'body','longbody'){$delay}else{0}
    $t2=if($Group -in 'headers','longheaders','cancel'){$delay}else{0}
    $t3=if($Group -eq 'listing'){$delay}else{0}
    $server=Start-Process python -ArgumentList "$PSScriptRoot/audit-local.py","$t1","$t2","$t3" -RedirectStandardOutput "$Out/clock" -RedirectStandardError "$Out/err" -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 550
    $flick=Start-Flick @{FLICK_TEST_HITS='1'}
    $clock=[Diagnostics.Stopwatch]::StartNew()
    if($Group -eq 'listing'){ Start-Sleep -Seconds 3; Describe }
    if((Pill).pill.act -contains 'Field' -or (Pill).visible){
        Composer
        if([In]::Front() -eq 'Flick pill'){
            [In]::Type('say ready')
            Mark; $clock.Restart(); [In]::Chord([uint16[]]@(13))
            if($Group -eq 'cancel'){Start-Sleep -Milliseconds ($i*400); Escape-Twice}
            $limit=if($Group -eq 'cancel'){4}else{$delay+6}
            while($clock.Elapsed.TotalSeconds -lt $limit -and (Fresh) -notmatch 'task finished|task failed'){
                Start-Sleep -Milliseconds 95
            }
            Start-Sleep -Milliseconds 400
            Describe
        } else {Write-Host "ROW $Group delay=$delay no composer";Describe}
    } else {Write-Host "ROW $Group delay=$delay hidden";Describe}
    if(!$flick.HasExited){ $flick.Kill(); $null=$flick.WaitForExit(4000) }
    if(!$server.HasExited){ $server.Kill(); $null=$server.WaitForExit(4000) }
}

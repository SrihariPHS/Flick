function Wait-Audit([scriptblock]$condition,[int]$seconds=15) {
    $until=[DateTime]::UtcNow.AddSeconds($seconds)
    while([DateTime]::UtcNow -lt $until){if(& $condition){return $true};Start-Sleep -Milliseconds 100}
    return $false
}
$dir=Join-Path $local 'codex'
$engine=Join-Path $dir 'codex-app-server-0.179.0.exe'
$part=Join-Path $dir 'codex-code-mode-host.exe'
$env:CODEX_HOME="$Out/home"
New-Item -ItemType Directory $dir,$env:CODEX_HOME -Force | Out-Null
if($Group -eq 'clean'){
    Set-Setting 'welcomed' $false
    $flick=Start-Flick @{FLICK_TEST_HITS='1'}
    $ok=Wait-Audit { (Pill).stage -match '^(SignIn|Trouble)' } 135
    Write-Host "ROW clean settled=$ok stage=$((Pill).stage) both=$((Test-Path $engine) -and (Test-Path $part))"
    if(!(Test-Path $part)){return}
    foreach($file in $part,$engine){
        $raw=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($file))
        $crt=([regex]::Matches($raw,'(?i)(VCRUNTIME140[_0-9]*|MSVCP140[_0-9]*)\.dll') | ForEach-Object Value | Sort-Object -Unique) -join ','
        Write-Host "ROW clean file=$([IO.Path]::GetFileName($file)) size=$((Get-Item $file).Length) msvc=$crt"
        $raw=$null
    }
    if(!$flick.HasExited){$flick.Kill(); $null=$flick.WaitForExit(5000)}
    Start-Sleep -Milliseconds 1200
    [IO.File]::WriteAllBytes($part,[byte[]]@())
    $flick=Start-Flick @{FLICK_TEST_HITS='1'}
    $ok=Wait-Audit { (Pill).stage -match '^(SignIn|Trouble)' } 20
    Write-Host "ROW broken-host settled=$ok stage=$((Pill).stage) bytes=$((Get-Item $part).Length) repaired=$(LogCount 'fetching the helper')"
    return
}
if($Group -eq 'hostloss'){
    [IO.File]::WriteAllBytes($part,[byte[]]@())
    [IO.File]::WriteAllBytes($engine,[byte[]]@())
    $flick=Start-Flick $base
    Composer; [In]::Type('host loss fixture'); Mark; [In]::Chord([uint16[]]@(13))
    $done=Wait-Audit { (Fresh) -match 'task finished|task failed' } 8
    Write-Host "ROW hostloss warning=$((Fresh) -match 'Handless') done=$done title=$((Pill).title) words=$((Pill).words) repaired=$(LogCount 'fetching the helper')"
    Stop-Process -Id $flick.Id -Force
    Set-Setting 'welcomed' $false
    $flick=Start-Flick @{FLICK_TEST_HITS='1'}
    foreach($i in 1..3) {
        $ok=Wait-Audit { (Pill).stage -match 'Trouble' } 8
        Write-Host "ROW bad-app round=$i trouble=$ok bytes=$((Get-Item $engine).Length) fetched=$(LogCount 'fetching the helper') error=$(LogCount 'assistant gone')"
        $null=Press 'settings' 'SetupAgent'; Start-Sleep -Milliseconds 1200
    }
    return
}
if($Group -eq 'slowchat'){
    $asked="$Out/asked.txt"
    $script=(Get-Content "$PSScriptRoot/server.ps1" -Raw).Replace('$messages = @(', 'Start-Sleep -Seconds 126; $messages = @(')
    Set-Content "$Out/slow.ps1" $script
    $server=Start-Process pwsh -ArgumentList '-NoProfile','-File',"$Out/slow.ps1",'-Port','8099','-Log',$asked -WindowStyle Hidden -PassThru
    Set-Setting 'provider' 'server'; Set-Setting 'model' 'house/model'
    Set-Setting 'server_url' 'http://127.0.0.1:8099/v1'; Set-Setting 'own_server' 'http://127.0.0.1:8099/v1'
    $flick=Start-Flick @{FLICK_TEST_HITS='1'}
    Write-Host "ROW slowchat ready=$(LogHas 'server Ready' 10)"
    Composer;[In]::Type('say ready'); Mark; $watch=[Diagnostics.Stopwatch]::StartNew(); [In]::Chord([uint16[]]@(13))
    $done=Wait-Audit { (Fresh) -match 'task finished|task failed' } 155
    Write-Host "ROW slowchat settled=$done seconds=$($watch.Elapsed.TotalSeconds) answered=$((Pill).words -eq 'Ready.') requests=$(@(Select-String -Path $asked -Pattern 'POST /v1/chat').Count) manifest=$((Fresh) -match 'task finished: answer')"
    return
}
if($Group -eq 'rescan'){
    foreach($scan in 3800,5700,8100,10400,14500) {
        Set-Setting 'welcomed' $true
        $flick=Start-Flick @{FLICK_FAKE_AGENT='1'; FLICK_TEST_HITS='1'; FLICK_TEST_SCAN="$scan"}
        Composer; [In]::Type('What is 17 plus 24?'); Mark; [In]::Chord([uint16[]]@(13))
        Start-Sleep -Milliseconds 300
        $initial=(Pill).phase
        $done=Wait-Audit {(Fresh) -match 'task finished|task failed'} ([int]($scan/1000)+3)
        Write-Host "ROW rescan scan=$scan initial=$initial settled=$done phase=$((Pill).phase) response=$((Pill).words) tasks=$(LogCount 'task finished')"
        Stop-Process -Id $flick.Id -Force
    }
    return
}
if($Group -eq 'coldmenu'){
    Set-Setting 'welcomed' $false
    foreach($delay in 0,500,1100,1900,3150){
        $flick=Start-Flick @{FLICK_FAKE_AGENT='1'; FLICK_TEST_HITS='1'; FLICK_FAKE_SIGNED_OUT='1'; FLICK_TEST_SCAN='5500'}
        Start-Sleep -Milliseconds $delay
        $opened=Press 'settings' 'Model'
        Start-Sleep -Milliseconds 3100
        [In]::Chord([uint16[]]@(0x1B))
        $ok=Wait-Audit {(Pill).stage -match 'SignIn'} 5
        Write-Host "ROW coldmenu delay=$delay pressed=$opened ready=$ok responsive=$($flick.Responding) signInButton=$($null -ne (Hit 'settings' 'SetupAgent' 1))"
        Stop-Process -Id $flick.Id -Force
    }
}

if($Group -in 'scan113','scan12'){
    $scan=if($Group -eq 'scan113'){113000}else{12000}
    Set-Setting 'welcomed' $true
    $flick=Start-Flick @{FLICK_FAKE_AGENT='1'; FLICK_TEST_HITS='1'; FLICK_TEST_SCAN="$scan"}
    Composer; [In]::Type('What is 17 plus 24?'); Mark; [In]::Chord([uint16[]]@(13))
    Start-Sleep -Milliseconds 480
    Write-Host "ROW scan=$scan initial=$((Pill).phase) draft=[$((Pill).draft)] responsive=$($flick.Responding)"
    $ok=Wait-Audit {(Pill).phase -eq 'Ready' -or (Fresh) -match 'task finished|task failed'} ([int]($scan/1000)+3)
    Start-Sleep -Milliseconds 1200
    Write-Host "ROW scan=$scan ready=$ok phase=$((Pill).phase) draft=[$((Pill).draft)] tasks=$(LogCount 'task finished') responsive=$($flick.Responding)"
    if((Pill).draft -eq 'What is 17 plus 24?') {
        Composer; [In]::Chord([uint16[]]@(13))
        $done=LogHas 'task finished' 6
        Write-Host "ROW scan=$scan resend=$done phase=$((Pill).phase) answer=[$((Pill).words)] tasks=$(LogCount 'task finished')"
    }
}

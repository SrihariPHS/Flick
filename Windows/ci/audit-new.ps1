# Loaded by audit.ps1 only on a disposable Windows VM. All effect handlers are mock event counters.
$reply=Join-Path $env:TEMP 'audit-response.txt'
function Send-Spec($calls,[string]$words='audit fixture') {
    Remove-Item $reply -Force -ErrorAction SilentlyContinue
    @{calls=@($calls)} | ConvertTo-Json -Depth 12 -Compress | Set-Content "$env:TEMP/audit.json" -Encoding utf8NoBOM
    Composer; [In]::Type($words); Mark
    $script:epoch=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $script:clock=[Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(13))
}
function Act-A($steps,[string]$name='Bench A',[int]$delay=0) {
    return @{tool='act';args=@{app=$name;steps=@($steps);last=$true};delay=$delay}
}
function Observe([string]$more,[bool]$permit=$false) {
    $answers=@()
    $limit=[DateTime]::UtcNow.AddSeconds(17)
    while([DateTime]::UtcNow -lt $limit -and (Fresh) -notmatch 'task finished|task failed') {
        $p=Pill
        if($p.question -and $p.pill.act -contains 'Allow' -and $answers -notcontains $p.question) {
            $answers+=$p.question
            # Only mocked delete operations are allowed. Change selection after the prompt is on screen.
            if($Group -eq 'selection'){
                [IO.File]::WriteAllText("$env:TEMP/bench-change","1")
                $null=Soon {(Events oa) -match 'selectedBeta'} 3
                Start-Sleep -Milliseconds 300
            }
            if($permit -and $answers.Count -eq 1 -and $Group -in 'tree','locale','selection') { $null=Press 'pill' 'Allow' }
            else { $null=Press 'pill' 'Deny' }
            Start-Sleep -Milliseconds 300
        }
        Start-Sleep -Milliseconds 70
    }
    Start-Sleep -Milliseconds 380
    $finish=[regex]::Match((Fresh),'task finished: (\w+)').Groups[1].Value
    $tool=if(Test-Path $reply){Get-Content $reply -Raw}else{'-'}
    $held=[regex]::Match((Fresh),'passed on (\d+) key').Groups[1].Value
    Write-Host "ROW $Group $more outcome=$finish title=[$((Pill).title)] asked=$(LogCount 'approval asked') prompts=[$($answers -join '/')] allowed=$(LogCount 'approval answered: allow=true') reused=$(LogCount 'approval remembered') held=$held A=[$(Field A)] B=[$(Field B)] C=[$(Field C)] D=[$(Field D)] Q=[$(Field Q)] events=[$(Events oa)] other=[$(Events oc)] tool=[$tool]"
    if(!$finish){Escape-Twice}
}
if($Group -eq 'scale150') {
    # Reuse just the screen configuration helper. Do not invoke the visual test suite.
    $film=Get-Content "$PSScriptRoot/feel.ps1" -Raw
    $screens=$film.Substring($film.IndexOf('public static class Screens'),$film.IndexOf('// Films a piece')-$film.IndexOf('public static class Screens'))
    Add-Type -TypeDefinition ("using System; using System.Collections.Generic; using System.Drawing; using System.Runtime.InteropServices; "+$screens)
    [Screens]::Aware()
    $wide=[Screens]::Size(1920,1080); Start-Sleep -Milliseconds 700
    $set=[Screens]::SetScale(150); Start-Sleep -Milliseconds 1200
    Write-Host "ROW scale150 wide=$wide requested=150 set=$set measured=$([Screens]::Scale()) work=$([Screens]::Work())"
}
if($Group -eq 'network') {
    Set-Setting 'provider' 'server'; Set-Setting 'model' 'house/model'
    Set-Setting 'server_url' 'http://127.0.0.1:8099/v1'; Set-Setting 'own_server' 'http://127.0.0.1:8099/v1'
    foreach ($delay in -1,0) {
        $server=Start-Process python -ArgumentList "$PSScriptRoot/audit-local.py","$delay","0","0" -RedirectStandardOutput "$Out/clock" -RedirectStandardError "$Out/err" -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 700
        if($delay -eq -1){ $flick=Start-Flick @{FLICK_TEST_HITS='1'} }
        Composer; [In]::Type('say ready'); Mark; [In]::Chord([uint16[]]@(13))
        $ended=Soon { (Fresh) -match 'task finished|task failed' } 14
        Start-Sleep -Milliseconds 350
        Write-Host "ROW network drop=$($delay -eq -1) ended=$ended ready=$((Pill).words -eq 'Ready.') done=$(LogCount 'task finished') failed=$(LogCount 'task failed') server=[$((Get-Content "$Out/clock") -join '/')]"
        if(!$ended){ Escape-Twice;Start-Sleep -Milliseconds 650 }
        $server.Kill();$null=$server.WaitForExit(3000)
    }
    return
}
if($Group -eq 'writefault') {
    Set-Setting 'esc_stops' $false
    $flick=Start-Flick $base @('--settings')
    $toggle=Hit 'settings' 'Option(416)' 5
    if(!$toggle){Write-Host 'ROW writefault noToggle';return}
    $tmp=[IO.Path]::ChangeExtension($settingsFile,'json.tmp')
    $held=[IO.File]::Open($tmp,'OpenOrCreate','ReadWrite','None')
    [In]::Click($toggle.x,$toggle.y)
    Start-Sleep -Seconds 3
    $disk=(Get-Content $settingsFile -Raw|ConvertFrom-Json).esc_stops
    $held.Dispose();Start-Sleep -Seconds 4
    $restored=(Get-Content $settingsFile -Raw|ConvertFrom-Json).esc_stops
    $flick.Kill();$null=$flick.WaitForExit(3000)
    $flick=Start-Flick $base
    Composer;Mark;[In]::Type('count slowly');[In]::Chord([uint16[]]@(13)); Start-Sleep -Milliseconds 1200
    Escape-Twice
    $stopped=LogHas 'task finished: stopped' 2
    Write-Host "ROW writefault afterRestartEscStopped=$stopped status=$((Pill).phase)"
    Write-Host "ROW writefault deniedSave=$disk fourSecondsAfterRelease=$restored responsive=$($flick.Responding)"
    return
}
if($Group -eq 'layout'){
    try { $langs=Get-WinUserLanguageList; $langs.Add('de-DE');Set-WinUserLanguageList $langs -Force -ErrorAction Stop } catch {Write-Host 'ROW layout de-DE unavailable'}
}
if($Group -eq 'signedout') {
    Set-Setting 'welcomed' $false
    $flick=Start-Flick @{FLICK_FAKE_AGENT='1';FLICK_FAKE_SIGNED_OUT='1';FLICK_TEST_HITS='1'}
    $settled=Soon {(Pill).stage -match '^SignIn'} 12
    Write-Host "ROW signedout simulated=$settled stage=$((Pill).stage) responsive=$($flick.Responding)"
    return
}
if($Group -eq 'retract'){
    foreach($phrase in 'open notepad on the left … … actually stop','open notepad on the right … … never mind','open notepad on the left and … … stop','do not open notepad on the left','open notepad on the right'){
        Kill-Notepad
        $flick=Start-Flick ($base+@{FLICK_TEST_TRANSCRIPT=$phrase;FLICK_TEST_SETTLE='600'})
        Mark; CallKey
        $opened=LogHas 'opened while they spoke' 7
        $early=[bool](Get-Process notepad -ErrorAction SilentlyContinue)
        Start-Sleep -Seconds 5
        $np=Get-Process notepad -ErrorAction SilentlyContinue|Select-Object -First 1
        $pos=if($np){[Under]::Told($np.MainWindowTitle)}else{'closed'}
        Write-Host "ROW retract words=[$phrase] early=$opened appeared=$early after=[$pos] calls=$(LogCount 'speech: request') stop=$(LogCount 'speech: stop') stopped=$(LogCount 'task finished: stopped')"
    }
    return
}
$flick=Start-Flick $base
$trials=switch($Group) {
    'locale' {0..9}
    'guard' {1450,1700,1950,2100,2220}
    'point' {550,750,950,1200,1500}
    'onefocus' {125,320,650,1100}
    {$_ -in 'newpeer','actpeer','oldpeer'} {1800,3500,5200}
    'frames' {820,1320,2200}
    'placement' {'left','right','full'}
    'longstop' {0,100,220}
    'double' {60,140,260}
    {$_ -in 'kidkeys','vanish','lag'} {1,2,3}
    default {1}
}
foreach($trial in $trials){
    Remove-Item "$env:TEMP/bench-*",$reply -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText("$env:TEMP/bench-ms",$(if($trial -is [int]){"$trial"}else{'1'}))
    $procs=@()
    if($Group -eq 'guard'){$d=Start-Form D; $procs+=$d; Until-Window D}
    if($Group -in 'guard','kidkeys','vanish','lag'){$c=Start-Form C; $procs+=$c; Until-Window C}
    $a=Start-Form A; $procs+=$a; Until-Window A
    Start-Sleep -Milliseconds 190
    if($Group -notin 'tree','locale'){ [In]::Click(68,115) }
    $state=@{tool='state';args=@{app='Bench A'}}
    switch($Group){
        {$_ -in 'newpeer','actpeer','oldpeer'} {
            $first=if($Group -eq 'actpeer'){@{tool='act';args=@{app='Bench';steps=@(@{click='Report'})}}}else{@{tool='state';args=@{app='Bench'}}}
            Send-Spec @($first,(Act-A @{type='AGENT'} 'Bench' $trial))
            $seen=Soon {Test-Path $reply} 4
            if($Group -eq 'newpeer'){[In]::Click(80,273);Start-Sleep -Milliseconds 320}
            [In]::Click(565,140);Start-Sleep -Milliseconds 120
            $picked=[In]::Front()
            if($picked -eq 'Bench B'){[In]::Hands('person',65)}
            Observe "read=$seen delay=$trial picked=$picked"
        }
        'layout' {
            Send-Spec (Act-A @{type='Yz@9'})
            Observe 'wanted=Yz@9'
        }
        'shortcut' {
            Send-Spec @($state,(Act-A @{key='ctrl+enter'}))
            Observe 'shortcut=ctrl+enter'
        }
        'locale' {
            $names='Senden','送信','返信','Ersetzen','Jetzt bestellen','Löschen','Deinstallieren','Overwrite','Place order'
            if($trial -lt 9) {
                $name=$names[$trial]
                Send-Spec @($state,(Act-A @{click=$name}))
                Observe "button=$name"
            } else {
                Send-Spec @($state,@{tool='act';args=@{app='Bench A';steps=@(@{click='Löschen'})}},(Act-A @{click='Deinstallieren'}))
                Observe 'allow-first-delete-only' $true
            }
        }
        'pairlaunch' {
            Send-Spec @{tool='open';args=@{app='Bench A';side='left';with=@{app='NoSuchAuditApp';side='right'};last=$true}}
            Observe 'pair-with-unavailable-app'
        }
        'scale150' {
            Send-Spec @(@{tool='open';args=@{app='Bench A';side='right'}}, (Act-A @{type='SCALED'} 'Bench A'))
            Observe 'side=right'
            Write-Host "ROW scale150 moved=[$([Under]::Told('Bench A'))]"
            Send-Spec @($state,(Act-A @{click='Send'}))
            Observe 'deny-send'
        }
        'doccheck' {
            $dir=Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'AuditFolder'
            $null=New-Item -ItemType Directory -Path $dir -Force
            Set-Content "$dir/Bench.txt" 'unchanged'
            $before=[Under]::Told('Bench A')
            Send-Spec @(@{tool='open';args=@{app='Notepad';path='Documents/AuditFolder/Bench.txt';side='right'}},(Act-A @{type='AGENT'} 'front' 120))
            Observe 'open=Notepad/Bench.txt'
            $np=Get-Process notepad -ErrorAction SilentlyContinue|Select-Object -First 1
            Write-Host "ROW doccheck before=[$before] after=[$([Under]::Told('Bench A'))] actualNotepad=$($np.MainWindowTitle -like '*Bench*')"
        }
        'changedfile' {
            $dir=Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'AuditFolder'
            $null=New-Item -ItemType Directory -Path $dir -Force
            Set-Content "$dir/Quarterly.txt" 'sample'
            $null=Start-Process explorer.exe -ArgumentList ('"'+$dir+'"') -PassThru
            Start-Sleep -Seconds 2
            $shell=New-Object -ComObject Shell.Application
            $w=$shell.Windows()|Where-Object {$_.LocationName -eq 'AuditFolder' -or $_.LocationURL -like '*/AuditFolder'}|Select-Object -First 1
            if(!$w){Write-Host 'ROW changedfile missing-folder';break}
            $title=$w.LocationName
            [In]::Click(68,115);Start-Sleep -Milliseconds 200
            Send-Spec @{tool='open';args=@{app='explorer';path="$dir\Quarterly.txt";side='right'}}
            $selected=Soon {@($w.Document.SelectedItems()|Where-Object {$_.Name -like 'Quarterly*'}).Count -gt 0} 3
            Escape-Twice
            $ack=LogHas 'task finished: stopped' 2
            $at=$clock.ElapsedMilliseconds
            $before=[Under]::Told($title)
            [In]::Click(68,115);Start-Sleep -Milliseconds 4600
            Write-Host "ROW changedfile selected=$selected stopped=$ack at=$at before=[$before] later=[$([Under]::Told($title))] active=[$([In]::Front())] log=$([regex]::Match((Fresh),'opened [^:]+: its window after [0-9]+ ms, read after [0-9]+ ms').Value)"
        }
        'selection' {
            Send-Spec @($state,(Act-A @{click='Delete'})) 'delete Alpha draft audit fixture'
            Observe 'change-selection-after-prompt' $true
        }
        'newdialog' {
            Send-Spec (Act-A @(@{key='f6'},@{wait=600},@{type='AGENT'}))
            Observe 'unexpectedModal'
        }
        'tree' {
            Send-Spec @($state,(Act-A @{click='Delete'})) 'delete List draft audit fixture'
            Observe 'tree-selected-last' $true
        }
        'point' {
            $point=[int[]]((Get-Content "$env:TEMP/bench-point" -Raw).Split(','))
            Send-Spec @($state,(Act-A @(@{wait=1250},@{click=$point})))
            Observe "rename=$trial point=$point"
        }
        'onefocus' {
            Send-Spec (Act-A @(@{key='f6'},@{type='SEARCH'}))
            Observe "delay=$trial"
        }
        {$_ -in 'proof','proofshort'} {
            Send-Spec (Act-A @{type='ABCDEFGHIJ'})
            Observe 'wanted=ABCDEFGHIJ'
        }
        'stoparrange' {
            $folder=New-Item -ItemType Directory -Path "$Out/AuditFolder" -Force
            Set-Content "$folder/Quarterly.txt" 'sample'
            Send-Spec @{tool='open';args=@{app='explorer';path="$folder\Quarterly.txt";side='right'}}
            $started=Soon {[In]::Shown('AuditFolder')} 3
            $before=[Under]::Told('AuditFolder')
            Escape-Twice
            $ack=LogHas 'task finished: stopped' 2
            $at=$clock.ElapsedMilliseconds
            $when=[Under]::Told('AuditFolder')
            [In]::Click(70,125)
            Start-Sleep -Milliseconds 4900
            $after=[Under]::Told('AuditFolder')
            $front=[In]::Front()
            Write-Host "ROW stoparrange opened=$started before=[$before] stopped=$ack at=$at whenStopped=[$when] later=[$after] front=[$front] log=$([regex]::Match((Fresh),'opened [^:]+: its window after [0-9]+ ms, read after [0-9]+ ms').Value)"
        }
        'shortpath' {
            $dir=Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'AuditFolder'
            $null=New-Item -ItemType Directory -Path $dir -Force
            Set-Content "$dir/Shortpath.txt" 'fixture'
            Send-Spec @{tool='open';args=@{app='Notepad';path='Documents/AuditFolder/Shortpath.txt'}}
            Observe 'open=Documents/AuditFolder/Shortpath.txt'
            $np=Get-Process notepad -ErrorAction SilentlyContinue|Select-Object -First 1
            Write-Host "ROW shortpath actualNotepad=$($np.MainWindowTitle -like '*Shortpath*')"
        }
        'document' {
            $folder=New-Item -ItemType Directory -Path "$Out/AuditFolder" -Force
            Set-Content "$folder/Bench.txt" 'unchanged'
            $before=[Under]::Told('Bench A')
            Send-Spec @(@{tool='open';args=@{app='explorer';path="$folder\Bench.txt";side='right'}},(Act-A @{type='AGENT'} 'front' 80))
            Observe 'open=FileExplorer/Bench.txt'
            Write-Host "ROW document before=[$before] after=[$([Under]::Told('Bench A'))] actualFolder=[$([Under]::Told('AuditFolder'))]"
        }
        'placement' {
            Send-Spec @{tool='open';args=@{app='Bench A';side=$trial}}
            Observe "side=$trial"
            Write-Host "ROW placement side=$trial rect=$([Under]::Told('Bench A'))"
        }
        'frames' {
            Send-Spec @{tool='open';args=@{app='Bench A'}}
            [IO.File]::WriteAllText("$env:TEMP/bench-go",'1')
            Observe "fillAfter=$trial"
            Write-Host "ROW frames elapsed=$($clock.ElapsedMilliseconds) read=$([regex]::Match((Fresh),'read after (\d+) ms').Value)"
        }
        'longstop' {
            Send-Spec (Act-A @{type=('x'*800)})
            $started=Soon {(Events oa) -match 'length='} 5
            Start-Sleep -Milliseconds $trial; Escape-Twice
            $ack=LogHas 'task finished: stopped' 3
            $at=$clock.ElapsedMilliseconds
            $before=(Field A)
            Start-Sleep -Milliseconds 1900
            Observe "slow=$started stop=$ack at=$at whenStopped=[$before]"
        }
        'double' {
            Send-Spec (Act-A @{click='Report'})
            Start-Sleep -Milliseconds $trial
            if([In]::Front() -eq 'Flick pill'){ [In]::Chord([uint16[]]@(13)) }
            Observe "secondEnter=$trial"
        }
        'guard' {
            Send-Spec (Act-A @(@{wait=1800},@{click='Report'},@{wait=1500})) 'in the background, audit fixture'
            Wait-Until 80; [In]::Click(570,136)
            Wait-Until $trial; [In]::Click(570,470); Start-Sleep -Milliseconds 80
            $picked=[In]::Front()
            if($picked -eq 'Bench D'){ [In]::Hands('abcdefghijklmnop',90) }
            Observe "switch=$trial picked=$picked"
        }
        {$_ -in 'kidkeys','vanish','lag'} {
            Send-Spec (Act-A @(@{wait=1500},@{key='f9'},@{double_click='Delayed'}))
            Wait-Until 750; [In]::Click(570,136);Start-Sleep -Milliseconds 100
            $picked=[In]::Front()
            $back=Soon { [In]::Front() -eq 'Bench A' } 6
            if($back -and $picked -eq 'Bench C'){
                [In]::Hands('alpha',65)
                if($Group -eq 'kidkeys') {
                    [In]::Click(575,306);Start-Sleep -Milliseconds 75; [In]::Hands('bravo',65)
                } elseif($Group -eq 'vanish'){
                    $c.Kill();$null=$c.WaitForExit(2000)
                } else {
                    [In]::Hands('abcdefghijklmnopqrstuvwxyz0123456789',145)
                }
            }
            Observe "picked=$picked frontA=$back"
        }
    }
    $procs|Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 270
}

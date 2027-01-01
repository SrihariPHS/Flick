# A spoken request through a real Windows sound device: a voice plays into a virtual cable, and the other end of that cable is
# this PC's microphone. Flick hears it the way it hears a person: capture, level, words, request. Only the AI is a stand-in.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Out)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; $results | Set-Content (Join-Path $Out 'results.txt'); break }
# ---------------------------------------------------------------- the cable
$at = Join-Path $env:RUNNER_TEMP 'cable'; New-Item -ItemType Directory -Force $at | Out-Null
curl.exe -fsSL --retry 3 --max-time 120 -o "$at.zip" 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack45.zip'
Expand-Archive "$at.zip" $at -Force
$sign = (Get-AuthenticodeSignature (Get-ChildItem $at -Filter '*.cat' | Select-Object -First 1).FullName).SignerCertificate
if ($sign) { $store = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPublisher', 'LocalMachine'); $store.Open('ReadWrite'); $store.Add($sign); $store.Close() }
Set-Service Audiosrv -StartupType Automatic; Start-Service Audiosrv, AudioEndpointBuilder -ErrorAction SilentlyContinue
$p = Start-Process (Join-Path $at 'VBCABLE_Setup_x64.exe') -ArgumentList '-i', '-h' -PassThru; if (!$p.WaitForExit(90000)) { $p.Kill() }
Start-Sleep 4; Restart-Service Audiosrv -Force -ErrorAction SilentlyContinue; Start-Sleep 2
$ends = @(Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | Where-Object Status -eq 'OK' | ForEach-Object FriendlyName)
$results.Add("INFO sound devices: $($ends -join ' | ')")
Check ([bool]@($ends -match 'CABLE Output')) 'this PC has a microphone'
foreach ($k in 'HKLM', 'HKCU') { foreach ($s in '', '\NonPackaged') { $r = "${k}:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone$s"; New-Item $r -Force -ErrorAction SilentlyContinue | Out-Null; Set-ItemProperty $r Value Allow -ErrorAction SilentlyContinue } }
$say = New-Object -ComObject SAPI.SpVoice; $voices = $say.GetVoices('Language=409')
$results.Add("INFO voices: $(0..($voices.Count - 1) | ForEach-Object { $voices.Item($_).GetDescription() })")
Install-Flick
# ---------------------------------------------------------------- spoken requests
$flick = Start-Flick @{ FLICK_FAKE_AGENT = '1'; FLICK_TEST_HITS = '1' }
[In]::Chord([uint16[]]@(0x1B)); Mark
CallKey
$ready = Soon { (Pill).title -in 'Listening', 'Hearing you…' } 20
Check $ready 'a call starts with a real microphone'
Shot 'mic-listening' 300
Check ((Pill).width -eq 112) "while it listens the pill is only as wide as its bars and Stop ($((Pill).width))"
Start-Sleep 1
$n = 0; $shown = $false
foreach ($c in @(@('What can you do?', 'what can you do'), @('Open Notepad', 'notepad'), @('Open Calculator', 'calculator'), @('Count slowly to five', 'count'))) {
    $say.Voice = $voices.Item($n++ % $voices.Count); Mark
    $null = $say.Speak($c[0], 1)   # goes on by itself while the pill is looked at
    $most = 0.0; $seen = ''
    while ($say.Status.RunningState -eq 2 -or !$say.WaitUntilDone(0)) { $x = Pill; if ($x.detail) { $seen = [string]$x.detail }; Start-Sleep -Milliseconds 60; if (!$shown) { $shown = $true; Shot 'mic-hearing' 250 } }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $came = Soon { (Fresh) -match 'speech: request' } 15
    Check $came "`"$($c[0])`" spoken aloud becomes a request, $($clock.ElapsedMilliseconds) ms after the last sound"
    $results.Add("INFO while speaking the pill knew: $seen")
    $null = Soon { (Fresh) -match 'task finished|task failed|speech ignored' } 20
    $results.Add("INFO $(((Fresh) -split "`n" | Where-Object { $_ -match 'speech|task|opened|heard' } | Select-Object -Last 8) -join ' / ')")
    Shot "mic-after-$n" 300
    Start-Sleep 2
}
Mark
# Silence must not become words.
Start-Sleep 8
Check (!((Fresh) -match 'speech: request')) 'eight seconds of silence ask for nothing'
Finish

# No mic, keys or account. -Corpus accepts the same 16 kHz mono PCM files
# used for Mac replay, with id and expected columns in manifest.csv.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Out, [string]$Corpus)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
New-Item -ItemType Directory -Force -Path $Out | Out-Null

function Words([string]$text) {
    [regex]::Matches($text.ToLowerInvariant(), "[a-z0-9']+") | ForEach-Object Value
}
function Errors([string[]]$want, [string[]]$got) {
    $row = 0..$got.Count
    foreach ($word in $want) {
        $next = @($row[0] + 1)
        for ($i = 0; $i -lt $got.Count; $i++) {
            $sub = $row[$i] + [int]($word -ne $got[$i])
            $next += [Math]::Min($sub, 1 + [Math]::Min($next[$i], $row[$i+1]))
        }
        $row = $next
    }
    $row[-1]
}
if ((Errors @('open','chrome') @('open','edge')) -ne 1 -or
    (Errors @('a','b') @()) -ne 2 -or (Errors @('a') @('a','b')) -ne 1) { throw 'Bad word count' }

if (!$Corpus) {
    # Generate synthetic requests on this runner. Set the file output before Speak.
    $Corpus = Join-Path $env:RUNNER_TEMP 'Flick-hearing'
    New-Item -ItemType Directory -Force -Path $Corpus | Out-Null
    $voice = New-Object -ComObject SAPI.SpVoice
    $voices = $voice.GetVoices('Language=409')
    if (!$voices.Count) { throw 'No English synthesis voice' }
    $index = 0
    $cases = foreach ($line in @('Open Notepad','Read the last line','Open Google Chrome',
        'Find the email from Priya','Stop','Please show me the latest file in Downloads',
        'Open the file named Friday','Open Chrome, no, open Edge','Flick, um, read the title',
        'Send a message to Sam, actually do not send it','Open Microsoft Word','What is on my screen',
        'Type the word hello in Notepad','Delete the last paragraph','Open Excel',
        'Read the first line and tell me the name of the person who wrote it')) {
        $id = "speech-$index"
        $file = New-Object -ComObject SAPI.SpFileStream
        $file.Format.Type = 18 # SAFT16kHz16BitMono
        $file.Open((Join-Path $Corpus "$id.wav"), 3, $false)
        try {
            $voice.Voice = $voices.Item(($index % $voices.Count))
            $voice.Rate = ($index % 5) - 2
            $voice.AudioOutputStream = $file
            [void]$voice.Speak($line, 0)
        } finally { $file.Close() }
        [pscustomobject]@{ id = $id; expected = $line }
        $index++
    }
    $cases | Export-Csv "$Corpus/manifest.csv"
}
$cases = @(Import-Csv "$Corpus/manifest.csv")
if (!$cases.Count) { throw 'No speech cases' }
Write-Host 'Batch decoding only. Windows online dictation requires a microphone and is unmeasured.'
# Flick is a GUI executable. Redirect its output and wait for all lines.
$env:FLICK_TEST_HEAR = '1'
$rows = foreach ($case in $cases) {
    $path = (Resolve-Path (Join-Path $Corpus "$($case.id).wav")).Path
    $log = Join-Path $Out "$($case.id).txt"
    $proc = Start-Process -PassThru -FilePath $Exe -ArgumentList @('--cohere-check', ('"' + $path + '"')) -RedirectStandardOutput $log
    if (!$proc.WaitForExit(180000)) { $proc.Kill(); throw "Timed out on $path" }
    $proc.WaitForExit()
    $lines = Get-Content $log
    if ($proc.ExitCode -eq 4 -or $proc.ExitCode -eq 3) {
        Write-Warning "Cohere unavailable on this runner ($lines)"
    } elseif ($proc.ExitCode) { throw "Speech check failed ($($proc.ExitCode)) for $path" }
    $expected = @(Words $case.expected)
    $seen = 0
    foreach ($line in $lines) {
        if ($line -match '^sapi unavailable') { Write-Warning $line; continue }
        if ($line -notmatch '^(sapi|second) (\d+) ms: (.*)$') { continue }
        $engine = if ($Matches[1] -eq 'sapi') { 'SAPI' } else { $seen++; 'Cohere' }
        $got = $Matches[3]
        [pscustomobject]@{ id=$case.id; engine=$engine; ms=[int]$Matches[2]; words=$expected.Count
            wrong=(Errors $expected @(Words $got)); text=$got }
    }
    if (!$proc.ExitCode -and $seen -ne 5) { throw "Missing warm decodes for $path" }
}
Remove-Item Env:FLICK_TEST_HEAR
if (!$rows) { throw 'Neither SAPI nor Cohere produced measurements' }
$rows | Export-Csv "$Out/hearing.csv"
foreach ($group in ($rows | Group-Object engine)) {
    $times = @($group.Group.ms | Sort-Object)
    $wrong = ($group.Group.wrong | Measure-Object -Sum).Sum
    $words = ($group.Group.words | Measure-Object -Sum).Sum
    Write-Host "$($group.Name) $wrong/$words wrong, $($times.Count) decodes, median $($times[[math]::Floor($times.Count/2)]) ms, worst $($times[-1]) ms"
    if ($wrong -ge $words) { throw "No usable $($group.Name) transcripts" }
}

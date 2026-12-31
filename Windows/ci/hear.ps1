# No mic, keys or account. -Corpus accepts the same 16 kHz mono PCM files
# used for Mac replay, with id and expected columns in manifest.csv.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Out, [string]$Corpus,
    [switch]$IncludeHoldout = ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch'))
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
New-Item -ItemType Directory -Force -Path $Out | Out-Null

function Words([string]$text) {
    [regex]::Matches($text.ToLowerInvariant(), "[a-z0-9']+") | ForEach-Object Value
}
function Category([string]$text) {
    $lower = $text.ToLowerInvariant()
    if ($lower -match "\b(priya|sam|mia)\b") { return "people's names" }
    if ($lower -match "\b(notepad|chrome|edge|microsoft word|excel|calculator)\b") { return "app names" }
    if (@(Words $text).Count -le 4) { return "short commands" }
    return "other"
}
# Group all variants of an utterance together, even if the manifest is reordered.
function CorpusSet([string]$sentence) {
    $key = (Words $sentence) -join ' '
    if ([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($key))[0] % 5 -eq 0) { return 'holdout' }
    return 'work'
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
    # The original prompts have already been used for tuning. Reserve new sentences
    # for the final manual run. No holdout audio is generated on pull requests.
    $lines = @(
        'Open Notepad',
        'Read the last line',
        'Open Google Chrome',
        'Find the email from Priya',
        'Stop',
        'Please show me the latest file in Downloads',
        'Open the file named Friday',
        'Open Chrome, no, open Edge',
        'Flick, um, read the title',
        'Send a message to Sam, actually do not send it',
        'Open Microsoft Word',
        'What is on my screen',
        'Type the word hello in Notepad',
        'Delete the last paragraph',
        'Open Excel',
        'Read the first line and tell me the name of the person who wrote it'
    )
    $training = $lines.Count
    if ($IncludeHoldout) {
        $lines += @('Show the email from Mia', 'Launch Calculator', 'Scroll down', 'Which folder has the latest report')
    }
    $index = 0
    $cases = foreach ($line in $lines) {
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
        [pscustomobject]@{ id = $id; expected = $line; category = (Category $line); set = if ($index -lt $training) { 'work' } else { 'holdout' } }
        $index++
    }
    $cases | Export-Csv "$Corpus/manifest.csv"
}
$rawCases = @(Import-Csv "$Corpus/manifest.csv")
if (!$rawCases.Count) { throw 'No speech cases' }
$cases = for ($index = 0; $index -lt $rawCases.Count; $index++) {
    $case = $rawCases[$index]
    [pscustomobject]@{
        id = $case.id
        expected = $case.expected
        category = if ($case.category) { $case.category } else { Category $case.expected }
        set = if ($case.set -in @('work', 'holdout')) { $case.set } else { CorpusSet $case.expected }
    }
}
Write-Host 'Batch decoding only. Windows online dictation requires a microphone and is unmeasured.'
Write-Host "Corpus split: $(@($cases | Where-Object set -eq 'work').Count) work, $(@($cases | Where-Object set -eq 'holdout').Count) held-out"
# Flick is a GUI executable. Redirect its output and wait for all lines.
$env:FLICK_TEST_HEAR = '1'
$rows = foreach ($set in @('work', 'holdout')) {
    if ($set -eq 'holdout' -and !$IncludeHoldout) { continue }
    Write-Host "Decoding $set set"
    foreach ($case in @($cases | Where-Object set -eq $set)) {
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
        [pscustomobject]@{ id=$case.id; set=$case.set; category=$case.category; engine=$engine; ms=[int]$Matches[2]
            words=$expected.Count; wrong=(Errors $expected @(Words $got)); expected=$case.expected; text=$got }
    }
    if (!$proc.ExitCode -and $seen -ne 5) { throw "Missing warm decodes for $path" }
    }
}
Remove-Item Env:FLICK_TEST_HEAR
if (!$rows) { throw 'Neither SAPI nor Cohere produced measurements' }
$rows | Export-Csv "$Out/hearing.csv"
Write-Host 'Wrong sentences (expected -> recognized)'
foreach ($row in @($rows | Where-Object wrong -gt 0 | Sort-Object set, category, id, engine)) {
    Write-Host "$($row.set) / $($row.category) / $($row.engine) / $($row.id): $($row.wrong)/$($row.words) wrong: `"$($row.expected)`" -> `"$($row.text)`""
}
foreach ($group in ($rows | Group-Object set, category, engine)) {
    $times = @($group.Group.ms | Sort-Object)
    $wrong = ($group.Group.wrong | Measure-Object -Sum).Sum
    $words = ($group.Group.words | Measure-Object -Sum).Sum
    Write-Host "$($group.Name): $wrong/$words wrong, $($times.Count) decodes, median $($times[[math]::Floor($times.Count/2)]) ms, worst $($times[-1]) ms"

}
if (!($rows | Where-Object { $_.text.Trim() })) { throw 'No usable transcripts' }

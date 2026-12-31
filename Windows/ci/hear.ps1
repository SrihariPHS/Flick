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
        end_ms = $case.end_ms
        category = if ($case.category) { $case.category } else { Category $case.expected }
        set = if ($case.set -in @('work', 'holdout')) { $case.set } else { CorpusSet $case.expected }
    }
}
Write-Host 'Timed from the last spoken sample. Online dictation needs a microphone and is unmeasured.'
Write-Host "Corpus split: $(@($cases | Where-Object set -eq 'work').Count) work, $(@($cases | Where-Object set -eq 'holdout').Count) held-out"
# An automatic pull request run only checks the work set once. Dispatch the
# full experiment by hand to get three reads and include fresh prompts.
$passes = if ($env:GITHUB_EVENT_NAME -eq 'pull_request') { 1 } else { 3 }
$env:FLICK_TEST_HEAR = "$passes"
$rows = foreach ($set in @('work', 'holdout')) {
    if ($set -eq 'holdout' -and !$IncludeHoldout) { continue }
    Write-Host "Decoding $set set"
    foreach ($case in @($cases | Where-Object set -eq $set)) {
        $path = (Resolve-Path (Join-Path $Corpus "$($case.id).wav")).Path
        $log = Join-Path $Out "$($case.id).txt"
        $env:FLICK_TEST_END_MS = $case.end_ms
        $proc = Start-Process -PassThru -FilePath $Exe -ArgumentList @('--cohere-check', ('"' + $path + '"')) -RedirectStandardOutput $log
        if (!$proc.WaitForExit(180000)) { $proc.Kill(); throw "Timed out on $path" }
        $proc.WaitForExit()
        $lines = Get-Content $log
        if ($proc.ExitCode) { throw "Speech check failed ($($proc.ExitCode)) for $path. $lines" }
        $expected = @(Words $case.expected)
        $seen = @{sapi=0; flick=0}
        foreach ($line in $lines) {
            if ($line -notmatch '^(sapi|flick) (-?\d+) ms: (.*)$') { continue }
            $engine = $Matches[1]
            $ms = [int]$Matches[2]
            $got = $Matches[3]
            $seen[$engine]++
            [pscustomobject]@{ id=$case.id; set=$case.set; category=$case.category; engine=$engine; pass=$seen[$engine]; ms=$ms
                words=$expected.Count; wrong=(Errors $expected @(Words $got)); expected=$case.expected; text=$got }
        }
        if (@($seen.Values | Where-Object { $_ -ne $passes }).Count) { throw "Incomplete reading of $path" }
    }
}
Remove-Item Env:FLICK_TEST_HEAR, Env:FLICK_TEST_END_MS -ErrorAction SilentlyContinue
if (!$rows) { throw 'No speech measurements' }
$rows | Export-Csv "$Out/hearing.csv"
Write-Host 'Wrong sentences (expected -> recognized)'
foreach ($row in @($rows | Where-Object wrong -gt 0 | Sort-Object set, category, id, engine, text -Unique)) {
    Write-Host "$($row.set) / $($row.category) / $($row.engine) / $($row.id): $($row.wrong)/$($row.words) wrong: `"$($row.expected)`" -> `"$($row.text)`""
}
foreach ($group in ($rows | Group-Object set, category, engine)) {
    # A missing or early result still counts against WER. It has no final-word latency.
    $times = @($group.Group.ms | Where-Object { $_ -ge 0 } | Sort-Object)
    $wrong = ($group.Group.wrong | Measure-Object -Sum).Sum
    $words = ($group.Group.words | Measure-Object -Sum).Sum
    $n = $times.Count
    $timing = if ($n) {
        $median = ($times[[math]::Floor(($n-1)/2)] + $times[[math]::Floor($n/2)]) / 2
        "median $median ms, worst $($times[-1]) ms"
    } else { 'no final transcript' }
    Write-Host "$($group.Name): $wrong/$words wrong, $n/$($group.Count) timed, $timing"
}
if (!($rows | Where-Object { $_.text.Trim() -and $_.ms -ge 0 })) { throw 'No usable transcripts' }
# These voices are clear, so what Flick acts on has to be nearly right, and never worse than what Windows heard.
$by = @{}; foreach ($e in 'sapi', 'flick') { $by[$e] = ($rows | Where-Object engine -eq $e | Measure-Object wrong -Sum).Sum }
$all = ($rows | Where-Object engine -eq 'flick' | Measure-Object words -Sum).Sum
Write-Host "In all: Windows alone $($by.sapi) of $all words wrong, Flick $($by.flick)"
if ($by.flick -gt $by.sapi -or $by.flick -gt $all * 0.05) { throw 'Flick hears worse than it should' }

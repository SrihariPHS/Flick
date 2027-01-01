# How long Flick takes to open a real web page and read it, build against build on the same PC, taking turns. The pages and the
# browser are real. Only the AI has fixed answers, so its time is not in it.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Out, [hashtable]$Builds, [int]$Rounds = 4)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; $results | Set-Content (Join-Path $Out 'results.txt'); break }
$asked = Join-Path $env:TEMP 'asked.txt'; Set-Content $asked ''
$body = Get-Content "$PSScriptRoot/server.ps1" -Raw
$pages = @(@{ n='wiki'; u='https://en.wikipedia.org/wiki/Microsoft_Windows'; f='Windows 95|References' }, @{ n='video'; u='https://www.youtube.com/results?search_query=imagine+dragons'; f='minutes|seconds' }, @{ n='short'; u='https://example.com/'; f='Example' }, @{ n='history'; u='https://en.wikipedia.org/wiki/History_of_Australia'; f='Gold rush|Federation' })
$branch = ($pages | ForEach-Object { "elseif (`$asked -match 'page $($_.n)') { if (`$steps) { Final 'Open.' } else { Call 'open' @{ app = 'Microsoft Edge'; path = '$($_.u)'; find = '$($_.f)' } } }" }) -join ' '
$mine = Join-Path $env:TEMP 'pages-server.ps1'
Set-Content $mine $body.Replace("elseif (`$asked -match 'Notepad')", "$branch elseif (`$asked -match 'Notepad')")
Start-Process pwsh -ArgumentList '-NoProfile', '-File', $mine, '-Port', '8099', '-Log', $asked -WindowStyle Hidden | Out-Null
Install-Flick
foreach ($k in @{ HideFirstRunExperience=1; RestoreOnStartup=5 }.GetEnumerator()) { New-Item 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -Force -EA 0 | Out-Null; Set-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' $k.Key $k.Value }
Set-Setting 'sharp' $false; Set-Setting 'provider' 'server'; Set-Setting 'server_url' 'http://127.0.0.1:8099/v1'; Set-Setting 'model' 'house/model'
$app = "$env:LOCALAPPDATA\Programs\Flick\Flick.exe"; $rows = @()
foreach ($r in 1..$Rounds) { foreach ($b in $(if ($r % 2) { $Builds.Keys | Sort-Object } else { $Builds.Keys | Sort-Object -Descending })) {
    Get-Process Flick, msedge -EA 0 | Stop-Process -Force; Start-Sleep 1
    Copy-Item $Builds[$b] $app -Force
    $null = Start-Flick @{ FLICK_TEST_HITS = '1' }; $null = LogHas 'the pill came to rest' 20
    foreach ($p in $pages) {
        $null = Composer; if (!(Focus-Composer)) { continue }
        [In]::Type("page $($p.n)"); Mark; Set-Content $asked ''
        [In]::Chord([uint16[]]@(0x0D)); $null = Soon { (Fresh) -match 'task finished|task failed' } 40
        $m = [regex]::Match((Fresh), 'its window after (\d+) ms, read after (\d+) ms')
        $line = (Get-Content $asked -Raw) -split '\\n' | Where-Object { $_ -match '^e\d+ ' -and $_ -match $p.f }
        $rows += [pscustomobject]@{ b = $b; n = $p.n; r = $r; window = [int]$m.Groups[1].Value; read = [int]$m.Groups[2].Value - [int]$m.Groups[1].Value; found = @($line).Count }
        $x = $rows[-1]; $results.Add("INFO $r $b $($p.n): window $($x.window) ms, then read $($x.read) ms, found $($x.found)")
        $results | Set-Content (Join-Path $Out 'results.txt')
        if ($r -eq 1) { Shot "page-$b-$($p.n)" 200 }
        Start-Sleep 1
    }
} }
foreach ($g in $rows | Group-Object n, b) { $s = @($g.Group.read | Sort-Object); $results.Add("INFO == $($g.Name): read median $($s[[int][math]::Floor(($s.Count - 1) / 2)]) ms, worst $($s[-1]) ms, found $($g.Group.found -join ' ')") }
Check ($rows.Count -eq $Rounds * $Builds.Count * $pages.Count) "every page was opened ($($rows.Count))"
Finish

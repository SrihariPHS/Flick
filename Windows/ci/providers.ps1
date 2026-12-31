# A disposable Windows runner, with no sign-ins or secrets. Each matrix job
# uses a different machine. Never enable a paid fallback or the fake agent.
param(
    [Parameter(Mandatory)][ValidateSet('opencode','ollama')][string]$Provider,
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$Out
)
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'This check requires a disposable GitHub-hosted runner.'
}
. "$PSScriptRoot/lib.ps1"
$ErrorActionPreference = 'Stop'
function Get-ProviderBinary($Uri, $Digest, $Name) {
    $folder = Join-Path $env:RUNNER_TEMP $Name
    $zip = "$folder.zip"
    curl.exe -fsSL --retry 3 --max-time 480 -o $zip $Uri
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash $zip).Hash -ne $Digest) { throw "$Name download failed verification" }
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $folder)
    $file = Get-ChildItem $folder -Recurse -Filter "$Name.exe" | Select-Object -First 1
    if (!$file) { throw "$Name executable is missing" }
    $env:PATH = "$($file.DirectoryName);$env:PATH"
    return $file.FullName
}
function Ask-Pill([int]$Left, [int]$Right, [string]$Run) {
    Composer
    if (!(Focus-Composer)) { throw 'Flick did not have the keyboard' }
    $question = "What is $Left plus ${Right}? Answer with just the number."
    [In]::Type($question)
    if ((Pill).draft -ne $question) {
        Start-Sleep -Milliseconds 400
        if ((Pill).draft -ne $question) { throw 'Input did not reach the pill' }
    }
    Mark
    $timer = [Diagnostics.Stopwatch]::StartNew()
    [In]::Chord([uint16[]]@(0x0D))
    $first = $null
    $expected = [string]($Left + $Right)
    while ($timer.Elapsed.TotalSeconds -lt 155) {
        $events = Fresh
        if ($null -eq $first -and $events -match '(?m)^([0-9.]+) provider first text') {
            $first = $timer.ElapsedMilliseconds
        }
        if ($events.Contains('allowance spent')) { throw "$Provider reached a usage limit. No answer verified." }
        if ($events.Contains('task failed') -or $events.Contains('assistant gone')) { throw "$Provider failed to complete the request" }
        if ($events.Contains('task finished:')) {
            $answer = (Pill).words
            if ($answer -and $answer.Trim().TrimEnd('.') -eq $expected) {
                $finish = $timer.ElapsedMilliseconds
                if ($null -eq $first) { throw 'No streamed text observed' }
                $msg = "$Provider $Run first text $first ms, answer $finish ms, checked $expected"
                Write-Host $msg
                Add-Content $env:GITHUB_STEP_SUMMARY $msg
                Shot "$Provider-$Run" 0
                return
            }
        }
        Start-Sleep -Milliseconds 20
    }
    throw "$Provider did not show the expected answer $expected in the pill."
}

try {
    Install-Flick
    Set-Setting 'taskbar_asked' $true
    Set-Setting 'auto_access' $false
    Set-Setting 'sharp' $false
    Set-Setting 'fast' $false
    Set-Setting 'effort' 0
    if ($Provider -eq 'ollama') {
        $binary = Get-ProviderBinary 'https://github.com/ollama/ollama/releases/download/v0.40.26/ollama-windows-amd64.zip' '29af00634c3e9122d0c48bc4973b96b5a1fd62ce359b0a25043c36c522bfc891' 'ollama'
        $env:OLLAMA_HOST = '127.0.0.1:11434'
        $env:OLLAMA_NO_CLOUD = '1'
        $env:OLLAMA_CONTEXT_LENGTH = '16384'
        $process = Start-Process $binary -ArgumentList 'serve' -WindowStyle Hidden -PassThru
        $url = 'http://127.0.0.1:11434'
        $model = 'qwen3:1.7b'
        for ($i = 0; $i -lt 30; $i++) {
            try { Invoke-RestMethod "$url/api/version" | Out-Null; break } catch { Start-Sleep -Seconds 1 }
        }
        $body = @{model=$model;stream=$false} | ConvertTo-Json
        Invoke-RestMethod "$url/api/pull" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 480 | Out-Null
        $row = (Invoke-RestMethod "$url/api/tags").models | Where-Object name -eq $model
        $info = Invoke-RestMethod "$url/api/show" -Method Post -ContentType 'application/json' -Body $body
        if (!$row -or $row.size -gt 6000000000 -or $info.capabilities -notcontains 'tools') { throw 'Missing tool-capable local model' }
        Set-Setting 'provider' 'server'
        Set-Setting 'server_url' "$url/v1"
        Write-Host "CPU-only hosted runner, $model"
    } else {
        $binary = Get-ProviderBinary 'https://github.com/anomalyco/opencode/releases/download/v2.7.0/opencode-windows-x64.zip' 'f4c6984bf4c2a1992ddaba521ffb6d2010928257b625a73c503f7f793c0dd7fa' 'opencode'
        $model = 'opencode/muse-ember-1.1-free'
        Set-Setting 'provider' 'opencode'
    }
    Set-Setting 'model' $model
    $flick = Start-Flick @{ FLICK_TEST_HITS='1' }
    if (!(LogHas 'provider ready' 50) -or (Fresh).Contains('fake agent')) { throw "$Provider failed to start" }
    Ask-Pill 17 24 'cold'
    Ask-Pill 15 38 'warm'
    Finish
} catch {
    Shot "$Provider-stopped" 0
    Add-Content $env:GITHUB_STEP_SUMMARY "FAILED $Provider $($_.Exception.Message)"
    throw
} finally {
    if ($flick) { Stop-Process -Id $flick.Id -ErrorAction SilentlyContinue }
    if ($process) { Stop-Process -Id $process.Id -ErrorAction SilentlyContinue }
}

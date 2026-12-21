# Install the published native build for the current Windows account.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$base = 'https://github.com/SrihariPHS/Flick/releases/download/windows-native-2'
$file = 'Flick-Windows-x64.exe'
$dir = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
try {
    $exe = Join-Path $dir.FullName $file
    Write-Host 'Downloading Flick for Windows x64...'
    Invoke-WebRequest "$base/$file" -UseBasicParsing -OutFile $exe
    Invoke-WebRequest "$base/$file.sha256" -UseBasicParsing -OutFile "$exe.sha256"
    $sum = (Get-Content -LiteralPath "$exe.sha256" -Raw).Trim()
    if ($sum -notmatch '^([0-9a-f]{64})  Flick-Windows-x64\.exe$' -or
        $Matches[1] -ne (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash) {
        throw 'Flick could not be verified. Nothing was installed.'
    }
    $process = Start-Process -FilePath $exe -ArgumentList '--quiet' -PassThru
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "Flick setup failed ($($process.ExitCode))." }
    Write-Host 'Installed. Open Flick from Start or press Ctrl+Alt+Right.'
} finally {
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}

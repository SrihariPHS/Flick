# Install the published native build for the current Windows account.
param([switch]$NoLaunch, [switch]$Uninstall)
# In a block of its own, so pasting it leaves your PowerShell window as it was.
& {
$ErrorActionPreference = 'Stop'
# Its progress bar makes Windows PowerShell download many times slower.
$ProgressPreference = 'SilentlyContinue'
if (-not [Environment]::Is64BitOperatingSystem) { throw 'Flick requires 64-bit Windows.' }
$installed = Join-Path $env:LOCALAPPDATA 'Programs\Flick\Flick.exe'
if ($Uninstall) {
    if (Test-Path -LiteralPath $installed) {
        $p = Start-Process -FilePath $installed -ArgumentList '--uninstall' -PassThru
        $p.WaitForExit()
        if ($p.ExitCode -gt 1) { throw "Could not uninstall Flick ($($p.ExitCode))." }
    } else { Write-Host 'Flick is not installed for this account.' }
    return
}
$base = 'https://github.com/SrihariPHS/Flick/releases/download/windows-native-9'
$file = 'Flick-Windows-x64.exe'
$dir = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
try {
    $exe = Join-Path $dir.FullName $file
    Write-Host 'Getting Flick...'
    Invoke-WebRequest "$base/$file" -UseBasicParsing -OutFile $exe
    Invoke-WebRequest "$base/$file.sha256" -UseBasicParsing -OutFile "$exe.sha256"
    $sum = (Get-Content -LiteralPath "$exe.sha256" -Raw).Trim()
    $record = [regex]::Match($sum, '^([0-9a-fA-F]{64})  Flick-Windows-x64\.exe$')
    $expected = $record.Groups[1].Value
    $actual = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    if (-not $record.Success -or $actual -ne $expected) {
        throw 'Flick could not be verified. Nothing was installed.'
    }
    $previous = $env:FLICK_NO_LAUNCH
    if ($NoLaunch) { $env:FLICK_NO_LAUNCH = '1' }
    try {
        $process = Start-Process -FilePath $exe -ArgumentList '--quiet' -PassThru
        $process.WaitForExit()
    } finally { $env:FLICK_NO_LAUNCH = $previous }
    if ($process.ExitCode -ne 0) { throw "Flick setup failed ($($process.ExitCode))." }
    if ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash -ne $expected) { throw 'The installed copy could not be verified.' }
    Write-Host 'Done. Flick is on your desktop and should be on the taskbar, and opening now.'
} finally {
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
}

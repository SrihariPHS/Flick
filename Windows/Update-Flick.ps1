# Flick Windows beta updater. Runs only when you start it.
[CmdletBinding()]
param([switch]$CheckOnly, [switch]$DownloadOnly)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = 'SrihariPHS/Flick'
$name = 'Flick-Setup-x64.exe'
$headers = @{ 'User-Agent' = 'Flick-Windows-Updater'; Accept = 'application/vnd.github+json' }
$releases = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=100" -Headers $headers -TimeoutSec 30
$release = $releases | Where-Object {
    -not $_.draft -and $_.tag_name -cmatch '^beta-[1-9][0-9]*$' -and
    [int]$_.tag_name.Substring(5) -ge 3 -and $_.assets.name -ccontains $name
} | Sort-Object { [int]$_.tag_name.Substring(5) } -Descending | Select-Object -First 1
if (!$release) { throw 'No compatible Flick Windows beta found.' }
$tag = $release.tag_name
$asset = $release.assets | Where-Object { $_.name -ceq $name } | Select-Object -First 1
$url = "https://github.com/$repo/releases/download/$tag/$name"
if ($asset.browser_download_url -cne $url -or $asset.digest -cnotmatch '^sha256:[0-9a-f]{64}$') {
    throw 'Missing or unexpected GitHub release metadata. No installer was launched.'
}
$windows = $env:OS -eq 'Windows_NT'
Write-Host "Latest Flick for Windows: $tag"
if ($windows) {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\FlickDesktop'
    $installed = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).DisplayVersion
    if ($installed -match '^Beta ([0-9]+)$' -and [int]$Matches[1] -ge [int]$tag.Substring(5) -and !$DownloadOnly) {
        Write-Host 'Flick is up to date.'
        return
    }
}
if ($CheckOnly) { return }
if (!$DownloadOnly) {
    if (!$windows -or ![Environment]::Is64BitOperatingSystem) { throw 'Flick requires 64-bit Windows.' }
    if (Get-Process -Name Flick -ErrorAction SilentlyContinue) { throw 'Quit Flick from the tray and run the updater again.' }
    if ((Read-Host "Download and open the unsigned $tag installer from $repo? [y/N]") -notin @('y','yes')) { return }
}
$folder = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
$file = Join-Path $folder.FullName $name
Write-Host "Downloading $tag..."
$keep = $false
try {
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $file -TimeoutSec 600
    if ($windows) { Set-Content -LiteralPath $file -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3`r`nHostUrl=$url" }
    if ((Get-Item -LiteralPath $file).Length -ne $asset.size -or
        (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ne $asset.digest.Substring(7)) {
        throw 'Installer did not match the published GitHub digest. Download discarded.'
    }
    Write-Host "Verified SHA-256 for $tag."
    if ($DownloadOnly) { $keep = $true; Write-Output $file; return }
    Start-Process -FilePath $file -Wait
} finally {
    if (!$keep) { Remove-Item -LiteralPath $folder.FullName -Recurse -Force }
}

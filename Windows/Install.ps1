# Install or update Flick for this Windows account, without administrator rights.
# Paste the install line again to update. Settings and sign-in are kept.
# The block keeps preferences local when pasted into Windows PowerShell 5.1.
param([switch]$NoLaunch, [switch]$Uninstall)
& {
    param($NoLaunch, $Uninstall)
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $installed = Join-Path $env:LOCALAPPDATA 'Programs\Flick\Flick.exe'
    if ($Uninstall) {
        if (-not (Test-Path -LiteralPath $installed)) { Write-Host 'Flick is not installed for this account.'; return }
        $p = Start-Process -FilePath $installed -ArgumentList '--uninstall' -PassThru
        $null = $p.Handle
        $p.WaitForExit()
        if ($p.ExitCode -gt 1) { throw "Could not uninstall Flick ($($p.ExitCode))." }
        return
    }
    if (-not [Environment]::Is64BitOperatingSystem) { throw 'Flick needs 64-bit Windows.' }
    if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'Flick needs Windows 10 version 1809 or newer.' }

    function Get-FlickDownload([string]$url, [string]$to) {
        $part = "$to.part"
        for ($try = 1; ; $try++) {
            try {
                Invoke-WebRequest $url -UseBasicParsing -OutFile $part -TimeoutSec 120
                Move-Item -LiteralPath $part -Destination $to -Force
                return
            } catch {
                Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
                if ($try -ge 3) { throw "Couldn't reach GitHub. Check your internet connection, then try again." }
                Start-Sleep -Seconds $try
            }
        }
    }
    function Get-FlickHash([string]$path) {
        try { (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash } catch {
            # 225 and 226 are what Windows says of a file its antivirus has blocked or taken away.
            $code = try { [IO.File]::OpenRead($path).Dispose(); 0 } catch { $_.Exception.GetBaseException().HResult -band 0xFFFF }
            if ($code -in 225, 226) { throw $blocked }
            throw
        }
    }
    $blocked = 'The antivirus on this PC blocked Flick, so it is not installed. Open Windows Security, then Protection history, and tell us the name it shows: https://github.com/SrihariPHS/Flick/issues'
    $tls = [Net.ServicePointManager]::SecurityProtocol
    $before = $env:FLICK_NO_LAUNCH
    $dir = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
    try {
        [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12
        $list = if ($env:FLICK_LATEST) { $env:FLICK_LATEST } else { 'https://raw.githubusercontent.com/SrihariPHS/Flick/main/latest.txt' }
        $downloads = if ($env:FLICK_DOWNLOADS) { $env:FLICK_DOWNLOADS } else { 'https://github.com/SrihariPHS/Flick/releases/download' }
        $file = Join-Path $dir.FullName 'latest.txt'
        Get-FlickDownload $list $file
        $rows = @(Get-Content -LiteralPath $file | Where-Object { $_ -cmatch '^windows-x64 ' })
        if ($rows.Count -ne 1 -or $rows[0] -cnotmatch '^windows-x64 (\d+\.\d+\.\d+) (windows-native-\d+) ([a-fA-F0-9]{64}) (Flick-Windows-x64\.exe)$') {
            throw 'The Flick download list could not be verified. Nothing was installed.'
        }
        $version, $tag, $expected, $name = $Matches[1], $Matches[2], $Matches[3], $Matches[4]
        if ((Test-Path -LiteralPath $installed) -and (Get-FlickHash $installed) -eq $expected) {
            Write-Host "Flick $version is already installed."
            if (-not $NoLaunch -and -not $before) { Start-Process -FilePath $installed }
            return
        }
        Write-Host "Getting Flick $version..."
        $exe = Join-Path $dir.FullName $name
        Get-FlickDownload "$downloads/$tag/$name" $exe
        if (-not (Test-Path -LiteralPath $exe)) { throw $blocked }
        if ((Get-FlickHash $exe) -ne $expected) { throw 'Flick could not be verified. Nothing was installed.' }
        if ($NoLaunch) { $env:FLICK_NO_LAUNCH = '1' }
        try {
            $p = Start-Process -FilePath $exe -ArgumentList '--quiet' -PassThru
            $null = $p.Handle
            $p.WaitForExit()
        } catch { throw "Windows couldn't start Flick. Check Windows Security for a blocked app, then try again." }
        if ($p.ExitCode -eq 5) {
            Write-Host 'Flick is busy. The update will finish the next time you open Flick.'
            return
        }
        if ($p.ExitCode -ne 0) { throw "Flick setup failed ($($p.ExitCode)). Quit Flick and try again." }
        if (-not (Test-Path -LiteralPath $installed)) { throw $blocked }
        if ((Get-FlickHash $installed) -ne $expected) {
            throw 'The installed copy could not be verified.'
        }
        Write-Host "Flick $version is installed. Open it from Start any time."
    } finally {
        $env:FLICK_NO_LAUNCH = $before
        [Net.ServicePointManager]::SecurityProtocol = $tls
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
} $NoLaunch.IsPresent $Uninstall.IsPresent

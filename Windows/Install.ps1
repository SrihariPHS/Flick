# Installs or updates Flick for this Windows account. No administrator needed. Paste this into PowerShell:
#
#   irm https://raw.githubusercontent.com/SrihariPHS/Flick/main/Windows/Install.ps1 | iex
#
# The same line again updates it. Your settings, sign-in and what you allowed are kept. To remove it, use
# Settings > Apps > Installed apps, or run this file with -Uninstall. To go back to the one you had before the last
# update, run it with -Previous.
#
# Plain ASCII, and nothing newer than PowerShell 5.1, which is the one every PC has.
param([switch]$NoLaunch, [switch]$Uninstall, [switch]$Previous)
# In a block of its own, so pasting it leaves your PowerShell window as it was.
& {
    param($NoLaunch, $Uninstall, $AsFile, $Previous)
    $ErrorActionPreference = 'Stop'
    # Its progress bar makes Windows PowerShell download many times slower.
    $ProgressPreference = 'SilentlyContinue'
    # Older PCs don't offer GitHub the kind of connection it needs until asked to.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $list = if ($env:FLICK_LATEST) { $env:FLICK_LATEST } else { 'https://raw.githubusercontent.com/SrihariPHS/Flick/main/latest.txt' }
    $downloads = if ($env:FLICK_DOWNLOADS) { $env:FLICK_DOWNLOADS } else { 'https://github.com/SrihariPHS/Flick/releases/download' }
    $installed = Join-Path $env:LOCALAPPDATA 'Programs\Flick\Flick.exe'
    $dir = $null

    # What went wrong, in words for whoever is reading. Anything else is unexpected and shown as it is.
    function Stop-Flick([string]$why) { throw (New-Object System.OperationCanceledException $why) }
    function Get-File([string]$url, [string]$to) {
        for ($try = 1; ; $try++) {
            try { return Invoke-WebRequest $url -UseBasicParsing -OutFile $to } catch {
                $status = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
                if ($status -ge 400 -and $status -lt 500) { Stop-Flick "GitHub doesn't have that download right now. Try again in a little while." }
                if ($try -ge 3) { Stop-Flick "Couldn't reach GitHub. Check your internet connection, then paste the line again." }
                Start-Sleep -Seconds $try
            }
        }
    }
    $blocked = 'The antivirus on this PC blocked Flick, so it is not installed. Open Windows Security, then Protection history, and tell us the name it shows: https://github.com/SrihariPHS/Flick/issues'
    function Get-Sum([string]$path) {
        try { (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLower() } catch {
            # 225 and 226 are what Windows says of a file its antivirus has blocked or taken away.
            $code = try { [IO.File]::OpenRead($path).Dispose(); 0 } catch { $_.Exception.GetBaseException().HResult -band 0xFFFF }
            if ($code -in 225, 226 -or -not (Test-Path -LiteralPath $path)) { Stop-Flick $blocked }
            throw
        }
    }
    function Start-Program([string]$path, [string]$with) {
        $before = $env:FLICK_NO_LAUNCH
        if ($NoLaunch) { $env:FLICK_NO_LAUNCH = '1' }
        try {
            $p = Start-Process -FilePath $path -ArgumentList $with -PassThru
            $null = $p.Handle   # so the exit code is still there once it has ended
            $p.WaitForExit()
            return $p.ExitCode
        } catch {
            $smart = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
            if ($smart -eq 1) { Stop-Flick "Smart App Control on this PC only opens apps Microsoft already knows, and Flick isn't one of them yet. Nothing was changed." }
            Stop-Flick "Windows didn't let Flick's installer open. If your antivirus says why, allow Flick there, then paste the line again."
        } finally { $env:FLICK_NO_LAUNCH = $before }
    }

    try {
        if ($Uninstall) {
            if (-not (Test-Path -LiteralPath $installed)) { Write-Host 'Flick is not installed for this account.'; return }
            $code = Start-Program $installed '--uninstall'
            if ($code -gt 1) { Stop-Flick "Couldn't remove Flick ($code). Quit it from the icons beside the clock, then try again." }
            return
        }
        if ($Previous) {
            $last = Join-Path $env:LOCALAPPDATA 'Flick\previous\Flick.exe'
            if (-not (Test-Path -LiteralPath $last)) { Stop-Flick 'There is no earlier Flick on this PC to go back to.' }
            # It is its own installer. It works from a copy, because the one it replaces is kept in its place.
            $dir = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('flick-' + [guid]::NewGuid()))).FullName
            $exe = Join-Path $dir 'Flick-Setup.exe'
            Copy-Item -LiteralPath $last $exe
            $code = Start-Program $exe '--quiet'
            if ($code -ne 0 -or (Get-Sum $installed) -ne (Get-Sum $exe)) { Stop-Flick "The earlier Flick couldn't be put back ($code). The one you had is still there." }
            Write-Host 'Done. The Flick you had before is back, with your settings. Paste the install line to return to the newest.'
            return
        }
        if (-not [Environment]::Is64BitOperatingSystem) { Stop-Flick 'Flick needs a 64-bit PC, and this one is 32-bit.' }
        if ([Environment]::OSVersion.Version.Build -lt 17763) { Stop-Flick 'Flick needs Windows 10 version 1809 or newer. Run Windows Update, then paste the line again.' }

        $dir = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('flick-' + [guid]::NewGuid()))).FullName
        $file = Join-Path $dir 'latest.txt'
        Get-File $list $file
        $rows = @{}
        foreach ($line in Get-Content -LiteralPath $file) {
            if ($line -match '^windows-(x64|arm64) (\d+\.\d+\.\d+) ([\w.-]+) ([0-9a-f]{64}) ([\w.-]+\.exe)$') {
                $rows[$Matches[1]] = @{ Version = $Matches[2]; Release = $Matches[3]; Sum = $Matches[4]; File = $Matches[5] }
            }
        }
        # Asked of the PC itself, because PowerShell can be running as another kind of program.
        $kind = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment').PROCESSOR_ARCHITECTURE
        $new = if ($kind -eq 'ARM64' -and $rows['arm64']) { $rows['arm64'] } else { $rows['x64'] }
        if (-not $new) { Stop-Flick "GitHub's list of downloads can't be read right now. Try again in a little while." }

        if ((Test-Path -LiteralPath $installed) -and (Get-Sum $installed) -eq $new.Sum) {
            Write-Host "Flick $($new.Version) is already on this PC, and it's the newest."
            if (-not $NoLaunch) { Start-Process -FilePath $installed }
            return
        }
        $updating = Test-Path -LiteralPath $installed
        Write-Host "Getting Flick $($new.Version)..."
        $exe = Join-Path $dir 'Flick-Setup.exe'
        Get-File "$downloads/$($new.Release)/$($new.File)" $exe
        if ((Get-Sum $exe) -ne $new.Sum) { Stop-Flick "The download didn't arrive in one piece, so it wasn't used. Nothing was changed. Paste the line again." }
        $code = Start-Program $exe '--quiet'
        if ($code -eq 5) { Write-Host 'Flick is busy. The update will finish the next time you open Flick.'; return }
        if ($code -ne 0 -or (Get-Sum $installed) -ne $new.Sum) {
            Stop-Flick "Flick couldn't be put in place ($code). $(if ($updating) { 'The one you had is still there. ' })Quit Flick if it's open, then paste the line again."
        }
        $next = if ($NoLaunch) { '' } elseif ($updating) { ' and is open again.' } else { ' and opening now. It shows you the rest.' }
        if ($next) { Write-Host "Done. Flick is on your desktop$next" } else { Write-Host 'Done. Flick is on your desktop.' }
    } catch [System.OperationCanceledException] {
        Write-Host ''
        Write-Host $_.Exception.Message -ForegroundColor Yellow
        # A script can end with a code. A pasted line must not close the window it was pasted in.
        if ($AsFile) { exit 1 }
        $global:LASTEXITCODE = 1
    } finally {
        if ($dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
} $NoLaunch.IsPresent $Uninstall.IsPresent ([bool]$PSCommandPath) $Previous.IsPresent

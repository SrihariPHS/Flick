# Flick's own boxes, light and dark: removing Flick and the word after it. The server and code boxes have checks of their own.
param([string]$Exe, [string]$Out)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Install-Flick
function Box([int]$seconds = 15) { for ($i = 0; $i -lt $seconds * 10; $i++) { if ([In]::Shown('Flick') -and [In]::Front() -eq 'Flick') { return $true }; Start-Sleep -Milliseconds 100 }; return $false }
function Says() {
    $all = [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', (New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ClassNameProperty), '#32770'))
    ($all | ForEach-Object { $_.FindAll('Children', [Windows.Automation.Condition]::TrueCondition) } | ForEach-Object { "$($_.Current.ControlType.ProgrammaticName -replace '.*\.'):$($_.Current.Name)" }) -join ' | '
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
foreach ($theme in 'light', 'dark') {
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $env:FLICK_THEME = $theme
    $p = Start-Process $installed '--uninstall' -PassThru
    Check (Box) "the question about removing Flick is in front ($theme)"
    $words = Says; Write-Host "BOX $words"
    Check ($words -match 'Text:Remove Flick\?' -and $words -match 'CheckBox:Also delete' -and $words -match 'Button:Remove' -and $words -match 'Button:Cancel') "a screen reader finds the question, the tick and both buttons ($theme)"
    Shot "remove-$theme"
    [In]::Hold(0x09, 1); Start-Sleep -Milliseconds 200; Shot "remove-$theme-tab" 100
    [In]::Hold(0x1B, 1)
    Check ($p.WaitForExit(8000) -and $p.ExitCode -eq 1 -and (Test-Path $installed)) "Esc leaves Flick where it is ($theme)"
}
$env:FLICK_THEME = 'dark'
$p = Start-Process $installed '--uninstall' -PassThru
Check (Box) 'asked again'
# Shift and Tab from the first answer is the tick.
[In]::Chord([uint16[]]@(0x10, 0x09)); Start-Sleep -Milliseconds 150; [In]::Hold(0x20, 1); Start-Sleep -Milliseconds 300
Shot 'remove-ticked' 100
[In]::Hold(0x0D, 1)
Start-Sleep -Seconds 3
Check (Box 25) 'it says that Flick was removed'
Write-Host "BOX $(Says)"
Shot 'removed'
[In]::Hold(0x0D, 1)
Check ($p.WaitForExit(8000) -and !(Test-Path $installed)) 'and Flick is gone'
Check (!(Test-Path $settingsFile)) 'with its settings, which was ticked'
Finish

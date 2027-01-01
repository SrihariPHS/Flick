# The real download, the real Claude Code and its real sign-in page on a new PC. No account: only a wrong code is given.
param([string]$Exe, [string]$Out)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Install-Flick
function Stage([string]$want, [int]$seconds = 20) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if ((Pill).stage -match $want) { return $true }; Start-Sleep -Milliseconds 200 }
    Write-Host "stage is $((Pill).stage)"; return $false
}
Set-Setting 'automatic_updates' $false
Set-Setting 'sharp' $false
Set-Setting 'welcomed' $false
Set-Setting 'provider' 'claude'
Set-Setting 'model' 'claude-sonnet'
$env:CLAUDE_CONFIG_DIR = Join-Path $env:TEMP 'claude-new-pc'
Write-Host "claude already on PATH: $((Get-Command claude -EA 0).Source)"
$began = Get-Date
$flick = Start-Flick @{ FLICK_TEST_HITS = '1' }
Check (Stage '^SignIn' 420) 'Claude is fetched and asks for a sign-in'
$results.Add("INFO ready to sign in with Claude after $([math]::Round(((Get-Date) - $began).TotalSeconds)) s")
Shot '01-sign-in'
Mark
Check (Press 'settings' 'SetupAgent') 'the sign-in button can be pressed'
Check (LogHas 'opening the sign-in page' 40) 'the real sign-in page is asked for and opened'
Check (Stage '^Waiting' 10) 'setup waits for the browser'
Start-Sleep -Seconds 8
Shot '02-browser'
Get-Process msedge, firefox, chrome -ErrorAction SilentlyContinue | ForEach-Object { if ($_.MainWindowTitle) { Write-Host "BROWSER $($_.ProcessName): $($_.MainWindowTitle)" } }
Get-Process msedge, firefox, chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
Shot '03-waiting'
Check (Press 'settings' 'Option(423)') 'a code can be entered by hand'
Start-Sleep -Seconds 1
Shot '04-code'
[In]::Hands('this-is-not-a-code#nope', 8); Shot '04-code-typed' 200; [In]::Hold(0x0D, 1)
Start-Sleep -Seconds 12
Shot '05-after-wrong-code'
Write-Host "STAGE after a wrong code: $((Pill).stage)"
Check ((Pill).stage -match '^(SignIn|Waiting|Trouble)' -and !$flick.HasExited) 'a wrong code leaves a way to try again'
if ((Pill).stage -match '^Waiting') { Check (Press 'settings' 'Option(419)') 'it can be started over'; Check (Stage '^SignIn' 60) 'and offers a fresh sign-in' }
Shot '06-again'
Check (Press 'settings' 'SetupAgent') 'sign-in can be pressed a second time'
Check (Stage '^Waiting' 40) 'and the page is asked for again'
Write-Host (Fresh)
Finish

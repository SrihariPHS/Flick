# What survives a delay, another Flick, or an update. The providers and the microphone are scripted.
param([string]$Exe, [string]$Out)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Install-Flick
Set-Setting 'automatic_updates' $false
Set-Setting 'sharp' $false
Set-Setting 'esc_stops' $true
function Ask-Flick([string]$words) { Composer; [In]::Type($words); [In]::Chord([uint16[]]@(13)) }
function Stop-FlickTask { [In]::Chord([uint16[]]@(27)); Start-Sleep -Milliseconds 105; [In]::Chord([uint16[]]@(27)) }

# A nested menu loop must hear Stop before the pending step, even if nobody dismisses it.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TrayMenu {
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string c,string title);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
    public static bool Open() {return FindWindow("#32768",null)!=IntPtr.Zero;}
    public static void Show() {PostMessage(FindWindow("Flick.Host","Flick"),0x8002,IntPtr.Zero,new IntPtr(0x0205));}
}
'@
$flick = Start-Flick ($base + @{ FLICK_TEST_TRANSCRIPT = 'stop' })
Kill-Notepad
Mark; Ask-Flick 'late step fixture'
Check (Soon { (Pill).phase -eq 'Thinking' }) 'the delayed step is pending'
CallKey
[TrayMenu]::Show()
Check (Soon { [TrayMenu]::Open() }) 'the tray menu opened during the call'
$stopped = LogHas 'task finished: stopped' 6
Check ($stopped -and (LogCount 'speech: stop') -eq 1 -and !(Get-Process notepad -ErrorAction SilentlyContinue)) 'spoken Stop took effect before the step without dismissing the menu by hand'
if ([TrayMenu]::Open()) { [In]::Chord([uint16[]]@(27)) }
Kill-Notepad

# Two corrections arrive before the first refusal. The user should get both back in order.
$receipt = Join-Path $env:TEMP 'flick-delegated.txt'
$refusal = Join-Path $env:TEMP 'flick-rejected.txt'
Remove-Item $receipt, $refusal -ErrorAction SilentlyContinue
$flick = Start-Flick ($base + @{ FLICK_TEST_REJECT = '1' })
Mark; Ask-Flick 'count slowly'
Check (Soon { (Test-Path $receipt) -and (Pill).phase -eq 'Thinking' }) 'the running task can take a correction'
Ask-Flick 'first correction'
Check (Soon { [In]::Front() -ne 'Flick pill' -and !(Pill).typing }) 'the first correction left the composer'
Ask-Flick 'second correction'
Check (Soon { Test-Path $refusal } 10) 'the provider turned down both corrections'
Stop-FlickTask
Check ((LogHas 'task finished: stopped' 5) -and (Soon { (Pill).draft -eq "first correction`nsecond correction" })) "both corrections came back in order [$((Pill).draft)]"

# An update must leave the person in the same running process with the same words.
foreach ($other in $false, $true) {
    $flick = Start-Flick $base
    Composer; [In]::Type('unsent content')
    Check (Soon { (Pill).draft -eq 'unsent content' }) 'the full draft is present'
    if ($other) {
        [In]::Chord([uint16[]]@(17,84))
        Check (Soon { (Pill).flicks -eq 2 -and (Pill).place -eq 2 -and !(Pill).draft }) 'another pill is open'
    }
    $code = Run-Exe $Exe @('--quiet') $quietNoLaunch
    if ($other -and !$flick.HasExited) { Composer; [In]::Chord([uint16[]]@(17,49)) }
    Check ($code -eq 5 -and !$flick.HasExited -and (Soon { (Pill).place -eq 1 -and (Pill).draft -eq 'unsent content' })) "the installer deferred and kept the draft (other pill open=$other, code=$code)"
    if (!$flick.HasExited) { $flick.Kill(); $null = $flick.WaitForExit(3000) }
    Remove-Item "$installDir/Flick.pending.*" -Force -ErrorAction SilentlyContinue
}

# A reader can keep the previous settings file open for longer than a few frames.
Set-Setting 'esc_stops' $false
$flick = Start-Flick $base @('--settings')
$hit = Hit 'settings' 'Option(416)'
$held = [IO.File]::Open($settingsFile,'Open','Read','ReadWrite')
try {
    [In]::Click($hit.x,$hit.y)
    Start-Sleep -Milliseconds 1600
} finally { $held.Dispose() }
Check (Soon { (Get-Content $settingsFile -Raw | ConvertFrom-Json).esc_stops }) 'double Esc was saved after the file was released'
$flick = Start-Flick $base
Mark; Ask-Flick 'count slowly'
Check (Soon { (Pill).phase -eq 'Thinking' }) 'the task started after restart'
Stop-FlickTask
Check (LogHas 'task finished: stopped' 4) 'double Esc works after a restart'

# The newest change must win even when the old file is held across a restart.
$flick = Start-Flick $base @('--settings')
$pending = [IO.Path]::ChangeExtension($settingsFile, 'json.pending')
$hit = Hit 'settings' 'Option(416)'
$held = [IO.File]::Open($settingsFile,'Open','Read','ReadWrite')
try {
    foreach ($value in $false, $true, $false) {
        [In]::Click($hit.x,$hit.y)
        Check (Soon { (Test-Path $pending) -and (Get-Content $pending -Raw | ConvertFrom-Json).esc_stops -eq $value }) "the last choice was kept (double Esc=$value)"
    }
    $flick = Start-Flick $base
} finally { $held.Dispose() }
Check (Soon { !(Test-Path $pending) -and (Get-Content $settingsFile -Raw | ConvertFrom-Json).esc_stops -eq $false }) 'the last change survived a restart during the lock'
Set-Setting 'esc_stops' $true

# This used to leave "count slowly" as an unsent draft. Wait for the second provider to receive it.
Remove-Item $receipt -ErrorAction SilentlyContinue
$flick = Start-Flick ($base + @{ FLICK_TEST_SCAN = '1800' })
Check (Soon { (Pill).phase -eq 'Ready' }) 'the first assistant is ready'
Ask-Flick 'have another Flick count'
Check (Soon { (Pill).flicks -eq 2 }) 'the requested second Flick appeared'
Check (Soon { (Test-Path $receipt) -and (Get-Content $receipt -Raw) -eq 'count slowly' } 12) 'the second assistant received the assignment without another Enter'

# Stop also applies to a delegated task still waiting for its provider.
$flick = Start-Flick ($base + @{ FLICK_TEST_SCAN = '2500' })
Remove-Item $receipt -ErrorAction SilentlyContinue
Check (Soon { (Pill).phase -eq 'Ready' }) 'the first assistant reconnected'
Ask-Flick 'have another Flick count'
Check (Soon { (Pill).flicks -eq 2 }) 'a second assistant is connecting'
Stop-FlickTask
Composer; [In]::Chord([uint16[]]@(17,50))
Check ((Soon { (Pill).place -eq 2 -and (Pill).draft -eq 'count slowly' } 10) -and !(Test-Path $receipt)) 'Stop kept a still connecting assignment as a draft'

# Once the server receives the POST it may spend minutes reading before the first headers.
$asked = Join-Path $env:TEMP 'flick-late-http.txt'
$server = Start-Process pwsh -ArgumentList '-NoProfile','-File',"$PSScriptRoot/server.ps1",'-Port','8099','-Log',$asked,'-ListDelay','4000','-ReplyDelay','16500' -WindowStyle Hidden -PassThru
Set-Setting 'provider' 'server'
Set-Setting 'model' 'house/model'
Set-Setting 'server_url' 'http://127.0.0.1:8099/v1'
$flick = Start-Flick @{ FLICK_TEST_HITS = '1' }
$ready = Soon { (Pill).phase -eq 'Ready' } 15
Check $ready 'a local model list that takes four seconds connects'
if ($ready) {
    Mark; Ask-Flick 'say ready'
    Check ((LogHas 'task finished: answer' 30) -and (Soon { (Pill).words -eq 'Ready.' }) -and @(Select-String -Path $asked -Pattern 'POST /v1/chat').Count -eq 1) 'a single POST got its answer after 16.5 seconds without headers'
}
Stop-Process -Id $server.Id -ErrorAction SilentlyContinue

# npm used to put cli.js behind claude.cmd. The CLI gets a long prompt with quotes and empty arguments.
# Use a disposable npm prefix and a local script, with no real Claude or account.
$prefix = Join-Path $env:TEMP 'Flick npm & tools'
$package = Join-Path $prefix 'node_modules/@anthropic-ai/claude-code'
New-Item -ItemType Directory -Path $package -Force | Out-Null
Set-Content "$prefix/claude.cmd" '@node "%~dp0\node_modules\@anthropic-ai\claude-code\cli.js" %*'
Set-Content "$package/cli.js" @'
const args = process.argv.slice(2);
if (args.join(' ') === 'auth status --json') { console.log('{"loggedIn":true}'); process.exit(0); }
const get = k => args[args.indexOf(k)+1];
require('readline').createInterface({input: process.stdin}).on('line', line => {
  const ok = get('--tools') === '' && get('--setting-sources') === '' &&
    JSON.parse(get('--settings')).fastMode === false && get('--system-prompt').includes('Final answer schema') &&
    JSON.parse(line).type === 'user' && line.includes('npm test');
  console.log(JSON.stringify({type:'result',result:JSON.stringify({result:'done',reply:ok?'npm answered':'bad arguments',goal:'answer',quote:''})}));
});
'@
Set-Setting 'provider' 'claude'
Set-Setting 'model' 'claude-sonnet'
$old = $env:PATH
try {
    $node = Split-Path (Get-Command node.exe).Source
    $env:PATH = "$prefix;$node;$env:SystemRoot\System32"
    $flick = Start-Flick @{ FLICK_TEST_HITS = '1'; FLICK_CODEX = "$prefix/absent.exe" }
} finally { $env:PATH = $old }
if (Soon { (Pill).phase -eq 'Ready' } 8) { Ask-Flick 'npm test' }
Check (Soon { (Pill).words -eq 'npm answered' } 8) 'Claude installed by npm received the prompt and replied through the pill'
Finish

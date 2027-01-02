# Real windows and pixels, with the scripted agent and simulated mic used by calls.ps1.
# Save only the area around the pill, with the same framing at each scale.
function Capsule([string]$state, [int]$delay = 420) {
    Start-Sleep -Milliseconds $delay
    $box = (Pill).box
    $s = [Screens]::Scale()
    $w = [int](452 * $s); $h = [int](156 * $s)
    $x = [int](($box[0] + $box[2] - $w) / 2); $y = [int]($box[3] - $h + 9 * $s)
    $bmp = New-Object System.Drawing.Bitmap $w,$h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $Out "pill-$theme-$scale-$state.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    if ($state -in 'working','controls') {
        # Sample inside the letters, clear of the dots, rim and leftmost button.
        # The automation title alone stays correct even if nothing was painted.
        $lo = 1.0; $hi = 0.0
        $left = $box[0] - $x; $top = $box[1] - $y
        for ($dx = [int](35*$s); $dx -lt 73*$s; $dx++) {
            for ($dy = [int](7*$s); $dy -lt 25*$s; $dy++) {
                $light = $bmp.GetPixel(($left+$dx), ($top+$dy)).GetBrightness()
                $lo = [Math]::Min($lo, [double]$light)
                $hi = [Math]::Max($hi, [double]$light)
            }
        }
        Check (($hi - $lo) -gt 0.22) "task label has visible ink ($state $theme $scale%)"
    }
    $g.Dispose(); $bmp.Dispose()
}
$script:top = $false
foreach ($scale in 100,150) {
    $got = [Screens]::SetScale($scale)
    Start-Sleep -Seconds 2
    if ($got -ne $scale) { Skip "capsule sheet needs $scale%"; continue }
    Stage-Set
    foreach ($theme in 'light','dark') {
        Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force
        Set-Setting 'show_words' $false
        Set-Setting 'composer_at' @()
        $flick = Start-Flick ($base + @{ FLICK_THEME = $theme; FLICK_TEST_TRANSCRIPT = 'what can you do' })
        Away; Composer
        Capsule 'idle'
        $s = [Screens]::Scale()
        Check ((Pill).width -eq [int](212*$s) -and (Pill).height -eq [int](32*$s)) "idle capsule ($theme $scale%)"
        [In]::Click($area.X + 50, $area.Y + 180)
        Away; Capsule 'drop'
        Check ((Pill).width -eq [int](32*$s)) "resting drop ($theme $scale%)"
        Composer
        [In]::Type('Open Calculator')
        Capsule 'type'
        [In]::Type(' and place it on the left while I work on the right')
        Capsule 'lines'
        Check ((Pill).width -eq [int](344*$s) -and (Pill).height -gt [int](32*$s)) "long draft grows upward ($theme $scale%)"
        [In]::Chord([uint16[]]@(0x11,0x41)); [In]::Chord([uint16[]]@(0x08))
        Check (Soon { (Pill).draft -eq '' }) "draft cleared before the call ($theme $scale%)"
        Mark; CallKey
        Capsule 'listen' 170
        Check (Soon { (Pill).title -eq 'Hearing you…' }) "voice begins ($theme $scale%)"
        Capsule 'voice' 220
        Check ((Pill).width -eq [int](112*$s) -and (Pill).height -eq [int](32*$s)) "speaking does not grow the capsule ($theme $scale%)"
        Check (LogHas 'task finished: answer' 12) "call answered ($theme $scale%)"
        Capsule 'answer'
        Check (Soon { (Pill).height -eq [int](32*$s) } 14) "the call returns to the meter ($theme $scale%)"
        Check (Press 'pill' 'Mute') "mute ($theme $scale%)"
        Away; Capsule 'mute'
        CallKey; Away
        Composer; [In]::Type('slowly count'); [In]::Chord([uint16[]]@(0x0D))
        Capsule 'working' 700
        $stop = Hit 'pill' 'Stop' 3
        if ($stop) {
            [In]::Move($stop.x,$stop.y)
            Capsule 'controls'
            Check ($null -ne (Hit 'pill' 'Pause' 2)) "the other controls appeared ($theme $scale%)"
            $over = Hit 'pill' 'Stop' 2
            Check ($stop.x -eq $over.x -and $stop.y -eq $over.y) "Stop stays put ($theme $scale%)"
            Mark; [In]::Click($stop.x,$stop.y)
            Check (LogHas 'task finished: stopped' 5) "Stop works ($theme $scale%)"
            Away; Capsule 'stopped'
        } else { Check $false "Stop is available ($theme $scale%)" }
        Composer; [In]::Type('send it'); [In]::Chord([uint16[]]@(0x0D))
        Check ($null -ne (Hit 'pill' 'Deny' 6)) "question ($theme $scale%)"
        Capsule 'approve'
        Mark; Press 'pill' 'Deny' | Out-Null
        Check (LogHas 'task finished: blocked' 8) "decline ($theme $scale%)"
        Away; Capsule 'blocked'
        Composer; [In]::Type('Open Notepad and type hello from Flick')
        Mark; [In]::Chord([uint16[]]@(0x0D))
        Check (LogHas 'task finished: verified' 15) "Notepad step verified ($theme $scale%)"
        Capsule 'done' 350
        Check ((Notepad-Text) -match 'Hello from Flick') "Notepad contains the text ($theme $scale%)"
        Kill-Notepad
    }
}
[Screens]::SetScale(100) | Out-Null

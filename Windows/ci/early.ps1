# A real recording through Windows dictation at microphone speed. The only
# substitutes here are a synthetic voice and the same scripted AI as calls.ps1.
function Speak-Pcm([string]$line) {
    $voice = New-Object -ComObject SAPI.SpVoice
    $voice.Voice = $voice.GetVoices('Language=409').Item(0)
    $voice.Rate = -2
    $file = New-Object -ComObject SAPI.SpFileStream
    $file.Format.Type = 18
    $path = Join-Path $env:RUNNER_TEMP 'flick-words.wav'
    $file.Open($path, 3, $false)
    try { $voice.AudioOutputStream = $file; [void]$voice.Speak($line, 0) } finally { $file.Close() }
    $bytes = [IO.File]::ReadAllBytes($path)
    $chunk = [Text.Encoding]::ASCII.GetString($bytes).IndexOf('data')
    if ($chunk -lt 0) { throw 'No speech data' }
    $begin = $chunk + 8
    $end = $begin + [BitConverter]::ToInt32($bytes, $chunk + 4)
    while ($end -gt $begin -and [Math]::Abs([int][BitConverter]::ToInt16($bytes, $end-2)) -lt 100) { $end -= 2 }
    return ,([byte[]]$bytes[$begin..($end-1)])
}
$name = Speak-Pcm 'Open Notepad'
$more = Speak-Pcm 'and type hello from Flick'
$pcm = [byte[]]($name + [byte[]]::new(3200) + $more)
$wav = Join-Path $Out 'open.wav'
$writer = [IO.BinaryWriter]::new([IO.File]::Create($wav))
try {
    $writer.Write([char[]]'RIFF'); $writer.Write([int](36 + $pcm.Length)); $writer.Write([char[]]'WAVEfmt ')
    $writer.Write(16); $writer.Write([short]1); $writer.Write([short]1); $writer.Write(16000); $writer.Write(32000)
    $writer.Write([short]2); $writer.Write([short]16); $writer.Write([char[]]'data'); $writer.Write($pcm.Length); $writer.Write($pcm)
} finally { $writer.Dispose() }
$results.Add("INFO synthetic speech, name ends at $($name.Length/32) ms, phrase ends at $($pcm.Length/32) ms")
Set-Setting 'offline' $true
Set-Setting 'sharp' $false
foreach ($trial in 1..5) {
    Kill-Notepad
    $flick = Start-Flick ($base + @{ FLICK_TEST_WAV = $wav })
    [In]::Chord([uint16[]]@(0x1B))
    Mark
    [In]::Chord([uint16[]]@(0x11, 0x12, 0xBE))
    $shown = 0
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $nextFrame = 0
    while ($timer.ElapsedMilliseconds -lt 8000) {
        if (!$shown -and (Get-Process notepad -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne 0)) {
            $shown = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        }
        if ($trial -eq 1 -and $timer.ElapsedMilliseconds -ge $nextFrame) {
            $at = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            Shot "voice-$at" 0
            $nextFrame += 150
        }
        if ($shown -and $trial -gt 1) { break }
        Start-Sleep -Milliseconds 20
    }
    if ((LogHas 'test: audio started' 5) -and (Fresh) -match 'test: audio started ([0-9.]+)' -and $shown) {
        $start = [long](1000 * [double]$Matches[1])
        $results.Add("INFO voice $trial start $start, visible Notepad $([math]::Round($shown-$start-$name.Length/32)) ms after its name")
    } else { Skip "No speech timing for recording $trial" }
    [void](LogHas 'task finished' 5)
    Get-Process Flick -ErrorAction SilentlyContinue | Stop-Process -Force
    Kill-Notepad
}
Set-Setting 'offline' $false
Set-Setting 'sharp' $true

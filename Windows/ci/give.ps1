# Handing Flick things: dropped from Explorer by hand, pasted, taken off again, and asked about afterwards.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out
)
. "$PSScriptRoot/lib.ps1"
trap { Shot '99-stopped' 0; break }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing, System.IO.Compression, System.IO.Compression.FileSystem
Install-Flick

# ------------------------------------------------------------------ the kinds of files people have
$dir = Join-Path $env:TEMP 'Things to give'
Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory $dir, "$dir/Holiday" | Out-Null
Set-Content "$dir/note.txt" 'Milk, eggs and bread'
[IO.File]::WriteAllText("$dir/Größen.csv", "Name;Größe`nZoë;42", [Text.Encoding]::Unicode)
[IO.File]::WriteAllBytes("$dir/film.mp4", [byte[]](0, 0, 0, 24, 102, 116, 121, 112))
function Paint([string]$to, [int]$w, [int]$h, [int]$up = 0) {
    $b = New-Object Drawing.Bitmap $w, $h; $g = [Drawing.Graphics]::FromImage($b)
    $g.Clear([Drawing.Color]::SteelBlue); $g.FillEllipse([Drawing.Brushes]::Gold, 40, 40, [int]($h / 2), [int]($h / 2)); $g.Dispose()
    if ($to.EndsWith('.jpg')) {
        # The note a phone leaves in a picture taken upright.
        $p = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([Drawing.Imaging.PropertyItem])
        $p.Id = 274; $p.Type = 3; $p.Len = 2; $p.Value = [byte[]]($up, 0); $b.SetPropertyItem($p)
        $b.Save($to, [Drawing.Imaging.ImageFormat]::Jpeg)
    } else { $b.Save($to, [Drawing.Imaging.ImageFormat]::Png) }
    $b.Dispose()
}
Paint "$dir/chart.png" 640 360
Paint "$dir/phone.jpg" 3000 2000 6
$zip = [IO.Compression.ZipFile]::Open("$dir/letter.docx", 'Create')
$s = New-Object IO.StreamWriter $zip.CreateEntry('word/document.xml').Open()
$s.Write('<w:document><w:body><w:p><w:r><w:t>Dear Sam, see you on Friday.</w:t></w:r></w:p></w:body></w:document>'); $s.Dispose(); $zip.Dispose()

$flick = Start-Flick ($base + @{ FLICK_THEME = 'dark' })
Start-Process explorer.exe "`"$dir`""
$root = [Windows.Automation.AutomationElement]::RootElement
function Find([string]$name) {
    # Shown with or without its ending, as the PC is set.
    $names = @($name, [IO.Path]::GetFileNameWithoutExtension($name))
    $item = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ControlTypeProperty), ([Windows.Automation.ControlType]::ListItem)
    for ($i = 0; $i -lt 20; $i++) {
        foreach ($w in $root.FindAll('Children', [Windows.Automation.Condition]::TrueCondition)) {
            if ($w.Current.ClassName -ne 'CabinetWClass') { continue }
            foreach ($e in $w.FindAll('Descendants', $item)) { if ($names -contains $e.Current.Name) { return $e } }
        }
        Start-Sleep -Milliseconds 400
    }
}
# Explorer to the upper left, clear of the pill.
if (-not (Find 'note.txt')) { Check $false 'Explorer shows the files'; Finish; return }
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class Ex { [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t); [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int t, bool r); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); }'
$ex = [Ex]::FindWindow('CabinetWClass', $null)
[Ex]::MoveWindow($ex, 0, 0, 1000, 480, $true) | Out-Null; Start-Sleep -Milliseconds 800

# Drags by hand, resting over the pill first. With -Back it is taken away again before letting go.
function Give([string]$name, [switch]$Back) {
    $e = Find $name; if (-not $e) { return $false }
    $r = $e.Current.BoundingRectangle; $x = [int]($r.X + [Math]::Min(40, $r.Width / 2)); $y = [int]($r.Y + $r.Height / 2)
    $b = (Pill).box; $tx = [int](($b[0] + $b[2]) / 2); $ty = [int](($b[1] + $b[3]) / 2)
    [In]::Move($x, $y); Start-Sleep -Milliseconds 120; [Mouse]::Down()
    for ($i = 1; $i -le 20; $i++) { [In]::Move([int]($x + ($tx - $x) * $i / 20), [int]($y + ($ty - $y) * $i / 20)); [In]::Nudge(); Start-Sleep -Milliseconds 20 }
    Start-Sleep -Milliseconds 500
    $script:over = (Pill).over; Shot "over-$($name -replace '\W', '-')" 0
    if ($Back) { for ($i = 1; $i -le 10; $i++) { [In]::Move([int]($tx + ($x - $tx) * $i / 10), [int]($ty + ($y - $ty) * $i / 10)); [In]::Nudge(); Start-Sleep -Milliseconds 20 }; [In]::Chord([uint16[]]@(0x1B)) }
    [Mouse]::Up(); Start-Sleep -Milliseconds 700
    return $true
}
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class Mouse { [DllImport("user32.dll")] static extern void mouse_event(uint f, int x, int y, uint d, IntPtr e); public static void Down() { mouse_event(2, 0, 0, 0, IntPtr.Zero); } public static void Up() { mouse_event(4, 0, 0, 0, IntPtr.Zero); } }'
# Sends the request and gives back what the model says it got.
function Asked([string]$words = 'handed fixture') {
    Focus-Composer | Out-Null; Mark
    [In]::Type($words); [In]::Chord([uint16[]]@(0x0D))
    if (-not (LogHas 'task finished' 25)) { return '' }
    Start-Sleep -Milliseconds 500; return (Pill).words
}
# The pill may have gone to rest when something was taken away again. Ctrl+N would then open another window in Explorer.
function Fresh-Talk() { Composer; if ([In]::Front() -ne 'Flick pill') { return }; [In]::Chord([uint16[]]@(0x11, 0x4E)); Start-Sleep -Milliseconds 400 }

# ------------------------------------------------------------------ dropped by hand, one kind after another
$kinds = @(
    @('note.txt', 'Milk, eggs and bread'), @('Größen.csv', 'Zoë;42'), @('letter.docx', 'Dear Sam, see you on Friday'),
    @('chart.png', '640x360 png'), @('phone.jpg', '1045x1568 jpg'), @('film.mp4', 'film\.mp4 \(.*\): a file whose'), @('Holiday', 'Holiday \(.*\): a folder'))
foreach ($k in $kinds) {
    $did = Give $k[0]; $p = Pill
    Check ($did -and $over) "$($k[0]): the pill shows it can be dropped"
    Check ($p.given -eq $k[0] -and $p.typing -and -not $p.over) "$($k[0]): it is on the pill, ready for your words ($($p.given))"
    Shot "given-$($k[0] -replace '\W', '-')" 0
    $said = Asked
    Check ($said -match $k[1]) "$($k[0]): the model gets it ($($said -replace '\s+', ' '))"
    Check ((Pill).given -eq '') "$($k[0]): it went with that request only"
    Fresh-Talk
}
Check ((Asked) -match 'nothing') 'a new talk starts with nothing'

# ------------------------------------------------------------------ carried over the pill and away again
Fresh-Talk
$did = Give 'note.txt' -Back; $p = Pill
Check ($did -and $over -and -not $p.over -and $p.given -eq '') 'taken away again, nothing is added'

# ------------------------------------------------------------------ pasted
Fresh-Talk
[Windows.Forms.Clipboard]::SetText('plain words'); Focus-Composer | Out-Null
[In]::Chord([uint16[]]@(0x11, 0x56)); Start-Sleep -Milliseconds 400; $p = Pill
Check ($p.draft -eq 'plain words' -and $p.given -eq '') 'words are pasted as words'
[In]::Chord([uint16[]]@(0x11, 0x41)); [In]::Chord([uint16[]]@(0x08)); Start-Sleep -Milliseconds 200
$b = New-Object Drawing.Bitmap 900, 500; [Drawing.Graphics]::FromImage($b).Clear([Drawing.Color]::Teal)
[Windows.Forms.Clipboard]::SetImage($b); Focus-Composer | Out-Null
[In]::Chord([uint16[]]@(0x11, 0x56)); Start-Sleep -Milliseconds 700
Check ((Pill).given -eq 'Picture') 'a copied picture is pasted as a picture'; Shot 'pasted-picture' 0
Check ((Asked) -match '900x500 png') 'and the model gets it'
Check ((Asked) -match '900x500 png') 'the next question can still be about it'
Fresh-Talk
# Paste and immediately ask, without giving the worker time to finish resizing first.
$b.Dispose()
$b = New-Object Drawing.Bitmap 3840,2160
$g = [Drawing.Graphics]::FromImage($b); $g.Clear([Drawing.Color]::SteelBlue); $g.Dispose()
[Windows.Forms.Clipboard]::SetImage($b); $b.Dispose()
Focus-Composer | Out-Null; [In]::Chord([uint16[]]@(0x11, 0x56))
Check ((Asked) -match '1568x882 png') 'an immediate request includes a 4K clipboard picture'
Fresh-Talk
$files = New-Object Collections.Specialized.StringCollection
Get-ChildItem $dir | ForEach-Object { [void]$files.Add($_.FullName) }
[Windows.Forms.Clipboard]::SetFileDropList($files); Focus-Composer | Out-Null
[In]::Chord([uint16[]]@(0x11, 0x56)); Start-Sleep -Milliseconds 700; $p = Pill
Check ($p.given -eq '5 things') "seven copied files: five go, and it says so ($($p.given))"; Shot 'pasted-many' 0

# ------------------------------------------------------------------ taken off, and nothing left behind
Check (Press 'pill' 'Detach') 'it can be taken off again'; Start-Sleep -Milliseconds 300
Check ((Pill).given -eq '') 'and then it is gone'
Check ((Asked) -match 'nothing') 'and does not go along'
Start-Sleep -Milliseconds 500
$left = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Flick/given') -File -ErrorAction SilentlyContinue)
Check ($left.Count -eq 0) "no copies of pictures are kept ($($left.Count))"
Check (LogLacks 'panicked') 'nothing broke on the way'
Finish

# A plain drawing surface for drive.ps1. A drag leaves ink only while the pen is on; S puts it away.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Flick Canvas'; $form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point 120, 90
$form.ClientSize = New-Object System.Drawing.Size 560, 400
$form.BackColor = [System.Drawing.Color]::White; $form.KeyPreview = $true
$script:pen = $true; $script:last = $null
$ink = New-Object System.Drawing.Pen ([System.Drawing.Color]::Black), 4
$form.Add_MouseDown({ param($s, $e) $script:last = $e.Location })
$form.Add_MouseUp({ $script:last = $null })
$form.Add_MouseMove({ param($s, $e)
    if ($script:pen -and $script:last) {
        $g = $form.CreateGraphics(); $g.DrawLine($ink, $script:last, $e.Location); $g.Dispose()
        $script:last = $e.Location
    }
})
$form.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'S') { $script:pen = $false } })
[System.Windows.Forms.Application]::Run($form)

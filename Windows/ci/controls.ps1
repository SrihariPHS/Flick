# One of each control for use.ps1. It writes what really reached it to the file it is given.
# With -Busy it stops answering for 2.5 seconds after the slider first moves, as an app under load does.
param([string]$Log, [switch]$Busy)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$got = [ordered]@{}
function Note($name, $value) { $got[$name] = $value; $got | ConvertTo-Json | Set-Content -Path $Log -Encoding UTF8 }
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Flick Controls'; $form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point 120, 90
$form.ClientSize = New-Object System.Drawing.Size 460, 360
function Place($c, $name, $y, $h) { $c.AccessibleName = $name; $c.SetBounds(20, $y, 260, $h); $form.Controls.Add($c) }
$size = New-Object System.Windows.Forms.ComboBox; $size.DropDownStyle = 'DropDownList'
[void]$size.Items.AddRange(@('Small', 'Medium', 'Extra Large')); $size.SelectedIndex = 0
$size.Add_SelectedIndexChanged({ Note 'size' $size.Text }); Place $size 'Size' 20 26
$agree = New-Object System.Windows.Forms.CheckBox; $agree.Text = 'I agree'
$agree.Add_CheckedChanged({ Note 'agree' $agree.Checked }); Place $agree 'I agree' 56 26
$volume = New-Object System.Windows.Forms.TrackBar; $volume.Maximum = 50
$volume.Add_ValueChanged({ if ($Busy -and -not $script:rested) { $script:rested = $true; [Threading.Thread]::Sleep(2500) }; Note 'volume' $volume.Value }); Place $volume 'Volume' 92 40
$list = New-Object System.Windows.Forms.ListBox; [void]$list.Items.AddRange(@('alpha.txt', 'beta.txt', 'gamma.txt'))
$list.Add_DoubleClick({ Note 'opened' $list.Text }); Place $list 'Files' 146 70
$menu = New-Object System.Windows.Forms.ContextMenu
[void]$menu.MenuItems.Add('Archive', [EventHandler]{ Note 'menu' 'Archive' })
$area = New-Object System.Windows.Forms.Button; $area.Text = 'Report'; $area.ContextMenu = $menu; Place $area 'Report' 230 34
$times = New-Object System.Windows.Forms.Button; $times.Text = 'Multiply by'
$times.Add_Click({ Note 'key' 'multiply' }); Place $times 'Multiply by' 280 34
# Ctrl+S opens the real Save dialog, a moment late as big apps do. The first time it takes 8 seconds and doesn't answer
# meanwhile, as on a slow PC that has not opened one yet.
$form.KeyPreview = $true
$slow = New-Object System.Windows.Forms.Timer; $slow.Interval = 700
$slow.Add_Tick({
    $slow.Stop()
    if (-not $script:warm) { $script:warm = $true; [Threading.Thread]::Sleep(7000) }
    $save = New-Object System.Windows.Forms.SaveFileDialog; $save.Filter = 'Text (*.txt)|*.txt'; $save.FileName = 'Untitled'
    if ($save.ShowDialog($form) -eq 'OK') { $script:saves++; Set-Content -LiteralPath $save.FileName -Value "save $script:saves"; Note 'saved' $save.FileName }
})
$saves = 0
$form.Add_KeyDown({ if ($_.Control -and $_.KeyCode -eq 'S') { $_.SuppressKeyPress = $true; $slow.Start() } })
[System.Windows.Forms.Application]::Run($form)

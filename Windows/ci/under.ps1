# A plain black window over the whole desktop, for feel.ps1. The pill is filmed over it, and it writes down every click that reaches it.
param([string]$Log)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Flick Under'; $form.FormBorderStyle = 'None'; $form.StartPosition = 'Manual'
$form.Bounds = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.BackColor = [System.Drawing.Color]::Black; $form.ShowInTaskbar = $false
$form.Add_MouseDown({ param($s, $e) $p = $form.PointToScreen($e.Location); Add-Content -Path $Log -Value "$($p.X),$($p.Y)" })
[System.Windows.Forms.Application]::Run($form)

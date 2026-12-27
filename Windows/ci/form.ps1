# A small form for skills.ps1. It writes what really reached it to the file it is given.
param([string]$Log, [string]$Position)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$got = [ordered]@{}
function Note($name, $value) { $got[$name] = $value; $got | ConvertTo-Json | Set-Content -Path $Log -Encoding UTF8 }
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Flick Form'; $form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point 120, 90
$form.ClientSize = New-Object System.Drawing.Size 420, 240
$label = New-Object System.Windows.Forms.Label; $label.Text = 'Phone'; $label.SetBounds(20, 24, 80, 24); $form.Controls.Add($label)
$phone = New-Object System.Windows.Forms.TextBox; $phone.AccessibleName = 'Phone'; $phone.SetBounds(110, 20, 260, 26)
if ($Log) { $phone.Add_TextChanged({ Note 'phone' $phone.Text }) }
$form.Controls.Add($phone)
if ($Position) {
    $form.Add_Shown({
        $p = $phone.PointToScreen([System.Drawing.Point]::new(16, 10))
        @{ x=$p.X; y=$p.Y; handle=$phone.Handle.ToInt64() } | ConvertTo-Json | Set-Content $Position
    })
}
$next = New-Object System.Windows.Forms.Button; $next.Text = 'Next'; $next.SetBounds(110, 70, 120, 34)
$finish = New-Object System.Windows.Forms.Button; $finish.Text = 'Finish'; $finish.SetBounds(110, 130, 120, 34); $finish.Visible = $false
$next.Add_Click({ $script:nexts++; Note 'next' $script:nexts; $finish.Visible = $true }); $form.Controls.Add($next)
$finish.Add_Click({ $script:ends++; Note 'finish' $script:ends }); $form.Controls.Add($finish)
$nexts = 0; $ends = 0
[System.Windows.Forms.Application]::Run($form)

# Runs once in my own copy of the test PC: the errand runner now asks my Mac server only.
$me=$PID
Get-CimInstance Win32_Process | ?{ $_.ProcessId -ne $me -and ($_.CommandLine -like '*errands*.ps1*' -or $_.Name -like 'Flick*') } | %{ Stop-Process -Id $_.ProcessId -Force -EA 0 }
Get-Process Flick* -EA 0 | Stop-Process -Force -EA 0
(Get-Content C:\Lab\errands.ps1 -Raw).Replace('10.0.2.2:18790','10.0.2.100') | Set-Content C:\Lab\errands-te.ps1 -Encoding UTF8
Set-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Run -Name Lab -Value '' -EA 0
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run /v Lab /t REG_SZ /d "conhost.exe --headless powershell -NoProfile -ExecutionPolicy Bypass -File C:\Lab\errands-te.ps1" /f
Get-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Run | Out-String
Start-Process conhost.exe -ArgumentList '--headless powershell -NoProfile -ExecutionPolicy Bypass -File C:\Lab\errands-te.ps1'

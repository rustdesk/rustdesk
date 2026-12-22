# L4 on a Windows host: install the build as a host (service as SYSTEM, --server in this session), then
# run hostl4.py flood and legit against it with a protocol-level controller.
param([string] $Dir, [string] $Label)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
foreach ($cfg in "$sysRoot\config", "$env:APPDATA\RustDesk\config") {
    New-Item -ItemType Directory -Force $cfg | Out-Null
    [IO.File]::WriteAllText("$cfg\RustDesk.toml", "password = '$env:RD_PW'`n", $utf8)
    [IO.File]::WriteAllText("$cfg\RustDesk2.toml", @"
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
"@, $utf8)
}
"Runner image: $env:ImageOS $env:ImageVersion; $Label = $(Get-Content "$Dir\SHA.txt"); RAM $([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)) GB"
$p = Start-Process -FilePath "$Dir\rustdesk.exe" -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { 'silent install still running after 240 s' }
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "rustdesk.exe pid $($_.ProcessId) session $($_.SessionId): $(($_.CommandLine -split ' ')[1])" }
"job session: $((Get-Process -Id $PID).SessionId)"
Set-Location $PSScriptRoot
$modes = if (Test-Path "$PSScriptRoot\MODES") { (Get-Content "$PSScriptRoot\MODES" -Raw).Trim() -split '\s+' } else { 'flood', 'legit' }
foreach ($m in $modes) { python -u hostl4.py $m }
'-- SYSTEM log: clipboard / Dropping lines (last 20, IDs redacted)'
Get-ChildItem -Recurse -LiteralPath "$sysRoot\log" -Filter *.log -Force -ErrorAction SilentlyContinue |
    Select-String -Pattern 'Dropping|clipboard' | Select-Object -Last 20 |
    ForEach-Object { '  ' + ($_.Line.Substring(0, [Math]::Min(240, $_.Line.Length)) -replace '\b\d{9,10}\b', '<id>') }

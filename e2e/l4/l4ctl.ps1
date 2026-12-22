# L4 on a Windows controller: the Flutter build connects by direct IP to a protocol-level host (ctll4.py).
param([string] $Dir, [string] $Label)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`n", $utf8)
"Runner image: $env:ImageOS $env:ImageVersion; $Label = $(Get-Content "$Dir\SHA.txt"); RAM $([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)) GB"
Set-Location $PSScriptRoot
python -u ctll4.py "$Dir\rustdesk.exe" flood
python -u ctll4.py "$Dir\rustdesk.exe" legit
'-- controller log: clipboard / Dropping lines (last 20, IDs redacted)'
Get-ChildItem -Recurse -LiteralPath "$env:APPDATA\RustDesk\log" -Filter *.log -Force -ErrorAction SilentlyContinue |
    Select-String -Pattern 'Dropping|clipboard|Connection|login' | Select-Object -Last 20 |
    ForEach-Object { '  ' + ($_.Line.Substring(0, [Math]::Min(240, $_.Line.Length)) -replace '\b\d{9,10}\b', '<id>') }

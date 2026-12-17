param([Parameter(Mandatory)] [string] $Case)
# Host turns keyboard permission off while a controller holds Left Ctrl. The host is the official
# rustdesk.exe installed as a service (the --server runs in the console session, which is also the
# job's session). case.py plays the connection manager and the controller(s).
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Step "setup: case=$Case image=$env:ImageOS $env:ImageVersion os=$((Get-CimInstance Win32_OperatingSystem).Caption) $([Environment]::OSVersion.Version)"
$out = 'C:\e2e-out'
New-Item -ItemType Directory -Force $out | Out-Null
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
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

Step "install"
$p = Start-Process -FilePath (Resolve-Path host\rustdesk.exe) -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { Write-Output 'silent install still running after 240 s' }
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'RustDesk is not listening on 21118' }
Get-ChildItem "$env:ProgramFiles\RustDesk" -Filter rustdesk.exe | ForEach-Object { "host exe: $($_.VersionInfo.FileVersion)" }
Start-Sleep 5

Step "processes and pipes before the case"
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "pid $($_.ProcessId) session $($_.SessionId): $($_.CommandLine)" }
"job session: $((Get-Process -Id $PID).SessionId)"
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | Where-Object { $_.CommandLine -match '--cm' } | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force
    "stopped a running CM: pid $($_.ProcessId)"
}
[IO.Directory]::GetFiles('\\.\pipe\') | Where-Object { $_ -match 'RustDesk' } | ForEach-Object { "pipe: $_" }

Step "case $Case"
$ErrorActionPreference = 'Continue'
python e2e\hostrevoke\case.py --case $Case --out "$out\summary.json" 2>&1 | Tee-Object "$out\case.txt"
$code = $LASTEXITCODE

Step "processes after the case"
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "pid $($_.ProcessId) session $($_.SessionId): $($_.CommandLine)" }

Step "RustDesk log lines"
foreach ($root in "$sysRoot\log", "$env:APPDATA\RustDesk\log") {
    Get-ChildItem -LiteralPath $root -Recurse -Force -Filter *.log -ErrorAction SilentlyContinue | ForEach-Object {
        $f = $_.FullName
        Select-String -LiteralPath $f -Pattern 'Change permission|connection manager|Start cm|mouse_cursor|Connection opened|Connection closed|keyboard|Fixed' -ErrorAction SilentlyContinue |
            Select-Object -Last 60 | ForEach-Object { "$($f.Substring($root.Length)): $($_.Line)" }
    }
} 2>&1 | Tee-Object "$out\log-lines.txt"
exit $code

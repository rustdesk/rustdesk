param([Parameter(Mandatory)] [string] $Cases)
# Installed Windows host (nightly rustdesk-1.5.5-x86_64.exe, --silent-install: service, --server in the
# console session = the job's session). case.py plays the connection manager and the controllers; the
# cases run one after another against the same host.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Step "setup: image=$env:ImageOS $env:ImageVersion os=$((Get-CimInstance Win32_OperatingSystem).Caption) $([Environment]::OSVersion.Version)"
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
Get-ChildItem "$env:ProgramFiles\RustDesk" -Filter rustdesk.exe | ForEach-Object { "host exe: $($_.VersionInfo.FileVersion) sha256 $((Get-FileHash $_.FullName).Hash)" }
Start-Sleep 5

$ErrorActionPreference = 'Continue'
foreach ($case in $Cases.Split(',')) {
    Step "case $case"
    Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | Where-Object { $_.CommandLine -match '--cm' } | ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force
        "stopped a running CM: pid $($_.ProcessId)"
    }
    $lines = python e2e\smoke\case.py --case $case --out "$out\summary-win-$case.json" 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $lines | Out-File -Encoding utf8 "$out\case-win-$case.txt"
    $lines | Select-String -Pattern 'check |typing control|socket closed|SwitchPermission|watcher' | ForEach-Object { $_.Line }
    "case.py exit $code"
}

Step "processes after the cases"
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "pid $($_.ProcessId) session $($_.SessionId)" }

Step "RustDesk log lines"
foreach ($root in "$sysRoot\log", "$env:APPDATA\RustDesk\log") {
    Get-ChildItem -LiteralPath $root -Recurse -Force -Filter *.log -ErrorAction SilentlyContinue | ForEach-Object {
        $f = $_.FullName
        Select-String -LiteralPath $f -Pattern 'Change permission|connection manager|Start cm|Connection opened|Connection closed|keyboard|Fixed|release|panicked' -ErrorAction SilentlyContinue |
            Select-Object -Last 120 | ForEach-Object { "$($f.Substring($root.Length)): $($_.Line -replace '\b\d{9,10}\b', '<id>')" }
    }
} 2>&1 | Out-File -Encoding utf8 "$out\log-lines-win.txt"
exit 0

# Starts `rustdesk.exe --server` as the runner user with direct IP access and runs the controller.
param([string] $Exe, [string] $Variant)
$ErrorActionPreference = 'Continue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Write-Output "::add-mask::$env:RD_PW"
$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText("$cfg\RustDesk.toml", "password = '$env:RD_PW'`n", $utf8)
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", @"
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
"@, $utf8)
$server = Start-Process $Exe -ArgumentList '--server' -PassThru
$deadline = (Get-Date).AddSeconds(120)
while (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) {
    if ((Get-Date) -gt $deadline) { Write-Output 'RustDesk did not open the direct access port'; exit 1 }
    Start-Sleep 2
}
Start-Sleep 5
$out = python e2e\bump_session.py
$rc = $LASTEXITCODE
$out | ForEach-Object { Write-Output $_ }
$os = "$env:ImageOS $env:ImageVersion"
$rows = $out | Where-Object { $_ -match '^[A-F]-[a-z0-9-]+: ' } | ForEach-Object {
    $case, $rest = $_ -split ': ', 2
    "| $Variant | $os | $case | $($rest -replace '\|', '<br>') |"
}
@("| arboard | runner image | case | result |", '|---|---|---|---|') + $rows |
    Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY
Get-ChildItem -Recurse "$env:APPDATA\RustDesk\log" -Filter *.log -ErrorAction SilentlyContinue | ForEach-Object {
    "== $($_.Name)"
    Select-String -Path $_.FullName -Pattern 'clipboard|arboard' | Select-Object -Last 40 | ForEach-Object { $_.Line }
}
Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
exit $rc

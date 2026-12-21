# W1 (#17396 format names) and W2 (CM read timeout) on master's Sciter x86 build.
param([string] $Exe, [string] $Only = 'all')
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-Config($dir, $extra = '') {
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText("$dir\RustDesk.toml", "password = '$env:RD_PW'`n", $utf8)
    [IO.File]::WriteAllText("$dir\RustDesk2.toml", @"
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
$extra
"@, $utf8)
}
function Wait-Listen {
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) {
        if ((Get-Date) -gt $deadline) { return $false }
        Start-Sleep 2
    }
    return $true
}
function Stop-RustDesk {
    Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 3
}
function Show-Log($root, $pattern, $last) {
    Get-ChildItem -Recurse -LiteralPath $root -Filter *.log -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $m = @(Select-String -LiteralPath $_.FullName -Pattern $pattern | Select-Object -Last $last)
        if ($m.Count) {
            "  == $($_.Directory.Name)\$($_.Name)"
            $m | ForEach-Object { '    ' + ($_.Line.Substring(0, [Math]::Min(300, $_.Line.Length))) }
        }
    }
}
$all = @()
function Run-Py([string[]] $PyArgs) {
    & python -u @PyArgs 2>&1 | ForEach-Object {
        $s = "$_"
        if ($s -match '^(validate|W1|W2|persist)') { $script:all += $s }
        $s
    }
}
$userLog = "$env:APPDATA\RustDesk\log"
$sysroot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
"Runner image: $env:ImageOS $env:ImageVersion; job session: $((Get-Process -Id $PID).SessionId)"

if ($Only -in 'all', 'w1') {
    Write-Output '== W1 validate the counting method (no RustDesk running)'
    Run-Py @('e2e\atoms.py', 'validate')

    Write-Output '== W1 real: rustdesk --server here, its CM spawned at login'
    Write-Config "$env:APPDATA\RustDesk\config"
    $server = Start-Process $Exe -ArgumentList '--server' -PassThru
    if (-not (Wait-Listen)) { Write-Output 'RustDesk did not open the direct access port'; exit 1 }
    Start-Sleep 5
    Run-Py @('e2e\w1.py', 'real')
    Write-Output '-- CM log (server_format_list return codes)'
    Show-Log $userLog 'server_format_list called, conn_id \d+, return|clipboard context' 20
    Stop-RustDesk
    Run-Py @('e2e\atoms.py', 'check', 'e2e\names_real.json')

    Write-Output '== W1 fake CM: the same format list with no RustDesk CM process'
    Run-Py @('e2e\w1.py', 'fake', $Exe)
    Stop-RustDesk
}

if ($Only -in 'all', 'w1off') {
    foreach ($case in @(@('noft', ''), @('hostoff', "enable-file-transfer = 'N'"))) {
        Write-Output "== W1 $($case[0]): file copy-paste off on one end"
        Write-Config "$env:APPDATA\RustDesk\config" $case[1]
        $server = Start-Process $Exe -ArgumentList '--server' -PassThru
        if (-not (Wait-Listen)) { Write-Output 'RustDesk did not open the direct access port'; exit 1 }
        Start-Sleep 5
        Run-Py @('e2e\w1.py', $case[0])
        Stop-RustDesk
    }
    Write-Config "$env:APPDATA\RustDesk\config"
}
if ($Only -eq 'w1off') { $all | ForEach-Object { Write-Output $_ }; exit 0 }

Write-Output '== installed host: --service as SYSTEM runs --server in this session'
Write-Config "$sysroot\config"
sc.exe create RustDeskE2E binPath= "`"$Exe`" --service" start= demand | Out-Null
sc.exe start RustDeskE2E | Out-Null
if (-not (Wait-Listen)) { Write-Output 'service did not open the direct access port'; exit 1 }
Start-Sleep 8
if ($Only -in 'all', 'w1') {
    Run-Py @('e2e\w1.py', 'service')
}
if ($Only -in 'all', 'w2') {
    Write-Output '== W2 image: a large image as the slow CM read'
    Run-Py @('e2e\w2.py', 'image')
    Write-Output '== W2 suspend: CM suspended for 2 s during one change (artificial)'
    Run-Py @('e2e\w2.py', 'suspend')
}
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
    $a = ($_.CommandLine -split ' ')[1]
    "  rustdesk.exe pid=$($_.ProcessId) session=$($_.SessionId) arg=$a"
}
Write-Output '-- SYSTEM --server/service log, clipboard lines'
Show-Log "$sysroot\log" 'clipboard' 40
Write-Output '-- user CM log, clipboard lines'
Show-Log $userLog 'Failed to get clipboard|clipboard context|server_format_list called, conn_id \d+, return' 20
sc.exe stop RustDeskE2E | Out-Null
Start-Sleep 3
Stop-RustDesk
sc.exe delete RustDeskE2E | Out-Null

Write-Output '== summary'
$all | ForEach-Object { Write-Output $_ }
@('### W1/W2 summary', '```') + ($all | ForEach-Object { $_.Substring(0, [Math]::Min(1500, $_.Length)) }) + @('```') |
    Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY

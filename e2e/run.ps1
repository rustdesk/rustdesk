# W1 (cliprdr format names), W2 (CM read timeout) and a Linux/macOS-style file sender, on one Sciter x86
# build (base = master, fix = the PR head). -Only: comma list of session,unix (w3 runs in its own step).
param([string] $Exe, [string] $Only = 'session,unix', [string] $Label = '')
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$want = @($Only -split ',' | ForEach-Object { $_.Trim() })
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
            $m | ForEach-Object { '    ' + ($_.Line.Substring(0, [Math]::Min(300, $_.Line.Length)) -replace '\b\d{9,10}\b', '<id>') }
        }
    }
}
$all = @()
function Run-Py([string[]] $PyArgs) {
    & python -u @PyArgs 2>&1 | ForEach-Object {
        $s = "$_"
        if ($s -match '^(validate|W1|W2|UNIX|persist)') { $script:all += $s }
        $s
    }
}
$userLog = "$env:APPDATA\RustDesk\log"
$sysroot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
"Runner image: $env:ImageOS $env:ImageVersion; job session: $((Get-Process -Id $PID).SessionId); build: $Label"

if ($want -contains 'session') {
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
}

Write-Output '== installed host: --service as SYSTEM runs --server in this session'
Write-Config "$sysroot\config"
sc.exe create RustDeskE2E binPath= "`"$Exe`" --service" start= demand | Out-Null
sc.exe start RustDeskE2E | Out-Null
if (-not (Wait-Listen)) { Write-Output 'service did not open the direct access port'; exit 1 }
Start-Sleep 8
if ($want -contains 'session') {
    Run-Py @('e2e\w1.py', 'service')
    Write-Output '== W2 normal: ordinary text and image copies, both directions, repeated'
    Run-Py @('e2e\w2.py', 'normal')
    Write-Output '== W2 image: a large image as the slow CM read'
    Run-Py @('e2e\w2.py', 'image')
    Write-Output '== W2 suspend: CM suspended for 2 s during one change (artificial)'
    Run-Py @('e2e\w2.py', 'suspend')
}
if ($want -contains 'unix') {
    foreach ($mode in 'ole', 'explorer') {
        Write-Output "== UNIX sender: a Linux/macOS-style file list (with a folder), pasted on the host by $mode"
        $dst = "C:\e2e-unix-$mode"
        Remove-Item -Recurse -Force $dst -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $dst | Out-Null
        Run-Py @('e2e\unixsend.py', $mode, $dst)
    }
}
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
    $a = ($_.CommandLine -split ' ')[1]
    "  rustdesk.exe pid=$($_.ProcessId) session=$($_.SessionId) arg=$a"
}
Write-Output '-- SYSTEM --server/service log, clipboard lines'
Show-Log "$sysroot\log" 'clipboard' 40
Write-Output '-- user CM log, clipboard lines'
Show-Log $userLog 'Failed to get clipboard|clipboard context|server_format_list called, conn_id \d+, return|file_contents' 30
sc.exe stop RustDeskE2E | Out-Null
Start-Sleep 3
Stop-RustDesk
sc.exe delete RustDeskE2E | Out-Null

Write-Output "== summary ($Label)"
$all | ForEach-Object { Write-Output $_ }
@("### $Label summary", '```') + ($all | ForEach-Object { $_.Substring(0, [Math]::Min(1500, $_.Length)) }) + @('```') |
    Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY

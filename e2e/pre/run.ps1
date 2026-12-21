# Pre-existing items found in the #17407 follow-up reviews, on one Sciter x86 build.
# -Items: comma list of a,b,c. -Trials: CM starts for (a).
param([string] $Dir, [string] $Items = 'a,b,c', [int] $Trials = 80, [string] $Label = '')
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Write-Output "::add-mask::$env:RD_PW"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$want = @($Items -split ',' | ForEach-Object { $_.Trim() })
$Exe = "$Dir\rustdesk.exe"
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
    sc.exe stop RustDeskE2E 2>&1 | Out-Null
    Start-Sleep 3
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
        if ($s -match '^(A-summary|A-trial .*(stuck|no destroy)|B-change|C-)') { $script:all += $s }
        $s
    }
}
$userLog = "$env:APPDATA\RustDesk\log"
$sysroot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
"Runner image: $env:ImageOS $env:ImageVersion; build: $Label = $(Get-Content "$Dir\SHA.txt")"

if ($want -contains 'c') {
    Write-Output '== (c) create_shortcut with TEMP on a full volume'
    & "$PSScriptRoot\c.ps1" -Exe "$Dir\r17407_shortcut.exe" | ForEach-Object { $s = "$_"; if ($s -match '^C-') { $script:all += $s }; $s }
}

Write-Config "$env:APPDATA\RustDesk\config"
sc.exe create RustDeskE2E binPath= "`"$Exe`" --service" start= demand | Out-Null

if ($want -contains 'b') {
    Write-Output '== (b) service host, raw frame of a large image held for 1.5 s'
    Write-Config "$sysroot\config"
    sc.exe start RustDeskE2E | Out-Null
    if (-not (Wait-Listen)) { Write-Output 'service did not open the direct access port'; exit 1 }
    Start-Sleep 8
    Run-Py @("$PSScriptRoot\b.py")
    Stop-RustDesk
}

if ($want -contains 'a') {
    Write-Output "== (a) $Trials CM starts with file transfer off in the service config only"
    Write-Config "$sysroot\config" "enable-file-transfer = 'N'"
    sc.exe start RustDeskE2E | Out-Null
    if (-not (Wait-Listen)) { Write-Output 'service did not open the direct access port'; exit 1 }
    Start-Sleep 8
    Run-Py @("$PSScriptRoot\a.py", "$Trials")
    Write-Output '-- user CM log, clipboard context lines (last 12)'
    Show-Log $userLog 'clipboard context' 12
    Stop-RustDesk
}

Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
    $a = ($_.CommandLine -split ' ')[1]
    "  rustdesk.exe pid=$($_.ProcessId) session=$($_.SessionId) arg=$a"
}
Stop-RustDesk
sc.exe delete RustDeskE2E | Out-Null
Write-Output "== summary ($Label)"
$all | ForEach-Object { Write-Output $_ }
@("### $Label summary", '```') + ($all | ForEach-Object { $_.Substring(0, [Math]::Min(1500, $_.Length)) }) + @('```') |
    Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY

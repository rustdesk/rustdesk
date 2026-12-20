param([Parameter(Mandatory)] [string] $Cases)
# Portable (not installed) host: the nightly rustdesk-1.5.5-x86_64.exe run by a standard user;
# controller A elevates it with a second, admin account's credentials in every case, so the SYSTEM
# portable-service helper injects the keys. case.py plays the connection manager and the controllers.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class Lw {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessWithLogonW(string user, string domain, string pw, int logonFlags,
        string app, StringBuilder cmd, int flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    static PROCESS_INFORMATION Spawn(string user, string pw, string cmd, string cwd, bool hide) {
        var si = new STARTUPINFO(); si.cb = Marshal.SizeOf(si);
        if (hide) { si.dwFlags = 1; si.wShowWindow = 0; }
        PROCESS_INFORMATION pi;
        if (!CreateProcessWithLogonW(user, ".", pw, 1, null, new StringBuilder(cmd), 0x400, IntPtr.Zero, cwd, ref si, out pi))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        return pi;
    }
    public static int Start(string user, string pw, string cmd, string cwd) {
        var pi = Spawn(user, pw, cmd, cwd, false);
        CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
        return pi.dwProcessId;
    }
    public static void Run(string user, string pw, string cmd, string cwd) {
        var pi = Spawn(user, pw, cmd, cwd, true);
        WaitForSingleObject(pi.hProcess, 60000);
        CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    }
}
'@

Step "setup: cases=$Cases image=$env:ImageOS $env:ImageVersion"
$out = 'C:\e2e-out'
New-Item -ItemType Directory -Force $out | Out-Null
function New-TestUser($name, [bool]$admin) {
    $pw = 'Aa1!' + [guid]::NewGuid().ToString('N')
    Write-Output "::add-mask::$pw" | Out-Host
    New-LocalUser -Name $name -Password (ConvertTo-SecureString $pw -AsPlainText -Force) -PasswordNeverExpires | Out-Null
    if ($admin) { Add-LocalGroupMember -Group Administrators -Member $name }
    [Lw]::Run($name, $pw, 'cmd.exe /c exit', 'C:\Windows')
    return $pw
}
$mainUser = 'e2ealice'
$mainPw = New-TestUser $mainUser $false
$env:BOB_USER = 'e2ebob'
$env:BOB_PW = New-TestUser 'e2ebob' $true
$env:RD_PW = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$env:RD_PW"

$home_ = "C:\Users\$mainUser"
$cfg = "$home_\AppData\Roaming\RustDesk\config"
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
$dir = "$home_\AppData\Local\rustdesk-portable"
New-Item -ItemType Directory -Force $dir | Out-Null
Copy-Item host\rustdesk.exe $dir
icacls $home_ /grant "${mainUser}:(OI)(CI)F" /T /Q | Out-Null
$exe = "$dir\rustdesk.exe"

Step "start RustDesk as $mainUser (standard user, not installed)"
$mainPid = [Lw]::Start($mainUser, $mainPw, "`"$exe`"", $home_)
Write-Output "main pid $mainPid"
$deadline = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep 2 }
if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'RustDesk is not listening on 21118' }
Start-Sleep 5
function Show-Procs {
    Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
        $o = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
        $cmd = $_.CommandLine -replace '--portable-service-shmem-name=\S+', '--portable-service-shmem-name=<x>'
        "pid=$($_.ProcessId) ppid=$($_.ParentProcessId) s=$($_.SessionId) owner=$($o.Sid) cmd=$cmd"
    }
}
Show-Procs
"job session: $((Get-Process -Id $PID).SessionId)"

Step "cases $Cases"
$ErrorActionPreference = 'Continue'
$env:E2E_CM_OPEN = '1'
$env:E2E_ELEVATE = 'logon'
$job = Start-Job -ScriptBlock {
    # Process list every 15 s while the cases run: shows when the SYSTEM helper comes and goes.
    while ($true) {
        $t = Get-Date -Format 'HH:mm:ss'
        Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
            $o = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
            $kind = if ($_.CommandLine -match '--portable-service') { 'helper' } elseif ($_.CommandLine -match '--cm') { 'cm' } else { 'other' }
            "$t pid=$($_.ProcessId) owner=$($o.Sid) $kind"
        }
        Start-Sleep 15
    }
}
foreach ($case in $Cases.Split(',')) {
    Step "case $case"
    $lines = python e2e\smoke\case.py --case $case --out "$out\summary-portable-$case.json" 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $lines | Out-File -Encoding utf8 "$out\case-portable-$case.txt"
    $lines | Select-String -Pattern 'check |typing control|socket closed|SwitchPermission|portable_service_running|elevation|watcher' | ForEach-Object { $_.Line }
    "case.py exit $code"
    Start-Sleep 20
}
Stop-Job $job
Receive-Job $job | Out-File -Encoding utf8 "$out\procs-portable.txt"

Step "processes after the cases"
Show-Procs

Step "RustDesk log lines"
$roots = "$home_\AppData\Roaming\RustDesk\log", 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log',
    'C:\Windows\System32\config\systemprofile\AppData\Roaming\RustDesk\log'
foreach ($root in $roots) {
    Get-ChildItem -LiteralPath $root -Recurse -Force -Filter *.log -ErrorAction SilentlyContinue | ForEach-Object {
        $f = $_.FullName
        Select-String -LiteralPath $f -Pattern 'portable|Change permission|Start cm|Connection opened|Connection closed|keyboard|Fixed|release|exit|panicked' -ErrorAction SilentlyContinue |
            Select-Object -Last 120 | ForEach-Object { "$($f.Substring($root.Length)): $($_.Line -replace '\b\d{9,10}\b', '<id>')" }
    }
} 2>&1 | Out-File -Encoding utf8 "$out\log-lines-portable.txt"
exit 0

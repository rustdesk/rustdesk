param([Parameter(Mandatory)] [string] $Label, [Parameter(Mandatory)] [string] $Dirs)
# #17581 fix e2e: file copy and paste between two Windows sessions through RustDesk, with different
# versions on the two sides. host\rustdesk.exe is installed as the host (service, console session).
# A throwaway account logs on through loopback RDP and runs ctl\rustdesk.exe (copied to C:\rd-ctl)
# as the controller, connecting to 127.0.0.1. drive.py drives it through agent.py.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Step "setup: $Label image=$env:ImageOS $env:ImageVersion os=$((Get-CimInstance Win32_OperatingSystem).Caption) $([Environment]::OSVersion.Version)"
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
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "pid $($_.ProcessId) session $($_.SessionId): $($_.CommandLine)" }
if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'RustDesk is not listening on 21118' }

# With a second user session, the host would ask the controller which session to show; keep it on
# the console session as with one user (share_rdp, read on each connection).
$uninst = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$is1 = '{54E86BC2-6C85-41F3-A9EB-1A94AC9B1F93}_is1'
$wow = $uninst -replace 'Microsoft', 'Wow6432Node\Microsoft'
$keys = 'HKLM:\Software\RustDesk\InstallState\RustDesk', "$uninst\$is1", "$wow\$is1", "$wow\RustDesk", "$uninst\RustDesk"
$key = $keys | Where-Object { (Get-ItemProperty -LiteralPath $_ -ErrorAction SilentlyContinue).InstallLocation } | Select-Object -First 1
if (-not $key) { $key = $keys[-1] }
Set-ItemProperty -LiteralPath $key share_rdp 'false'
Write-Output "share_rdp=false in $key"

Step "second session over loopback RDP"
$cd = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CredentialsDelegation'
foreach ($k in 'AllowSavedCredentialsWhenNTLMOnly', 'AllowSavedCredentials') {
    New-Item -Force "$cd\$k" | Out-Null
    Set-ItemProperty $cd $k 1
    Set-ItemProperty "$cd\$k" 1 'TERMSRV/*'
}
Set-ItemProperty $cd ConcatenateDefaults_AllowSavedNTLMOnly 1
Set-ItemProperty $cd ConcatenateDefaults_AllowSaved 1
$tsc = 'HKCU:\Software\Microsoft\Terminal Server Client'
New-Item -Force $tsc | Out-Null
Set-ItemProperty $tsc AuthenticationLevelOverride 0
# The client runs in the host's console session and would move the host's cursor to follow the
# controller session's pointer; minimize it, keeping the controller session rendering.
Set-ItemProperty $tsc RemoteDesktop_SuppressWhenMinimized 2 -Type DWord
$user = 'e2ectl'
$upw = 'Aa1!' + [guid]::NewGuid().ToString('N')
Write-Output "::add-mask::$upw"
New-LocalUser -Name $user -Password (ConvertTo-SecureString $upw -AsPlainText -Force) -PasswordNeverExpires | Out-Null
Add-LocalGroupMember -Group Administrators -Member $user
$account = "$env:COMPUTERNAME\$user"
cmdkey "/generic:TERMSRV/127.0.0.2" "/user:$account" "/pass:$upw" | Out-Null
# RDP's own clipboard redirection (rdpclip, files included) would sync the two sessions' clipboards
# and replace each copy before RustDesk reads it: turn it off for this session.
$tsp = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
New-Item -Force $tsp | Out-Null
Set-ItemProperty $tsp fDisableClip 1 -Type DWord
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' fDisableClip 1 -Type DWord
# mstsc /v: takes its other settings from Default.rdp.
$docs = [Environment]::GetFolderPath('MyDocuments')
[IO.File]::WriteAllText("$docs\Default.rdp", "redirectclipboard:i:0`r`nredirectdrives:i:0`r`n", $utf8)
$client = Start-Process mstsc.exe -ArgumentList '/v:127.0.0.2 /w:1600 /h:1000' -PassThru
$session = $null
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline -and -not $session) {
    Start-Sleep 3
    $e = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Where-Object {
        (Invoke-CimMethod -InputObject $_ -MethodName GetOwner).User -eq $user }
    if ($e) { $session = @($e)[0].SessionId }
}
(query session 2>&1) | ForEach-Object { Write-Output $_ }
# rdpclip carries the redirection inside the session; stop it there too.
Get-CimInstance Win32_Process -Filter "Name='rdpclip.exe'" | Where-Object { $_.SessionId -eq $session } | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force
    "stopped rdpclip pid $($_.ProcessId) in session $session"
}
Start-Sleep 2
Get-CimInstance Win32_Process -Filter "Name='rdpclip.exe'" | ForEach-Object { "rdpclip still running: pid $($_.ProcessId) session $($_.SessionId)" }
if (-not $session) { throw "no RDP session for $user (client exited: $($client.HasExited))" }
Write-Output "controller session: $session, host and job session: $((Get-Process -Id $PID).SessionId)"
Add-Type -Namespace E2e -Name User32 -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);'
Get-Process mstsc | Where-Object { $_.MainWindowHandle -ne 0 } | ForEach-Object {
    [E2e.User32]::ShowWindow($_.MainWindowHandle, 6) | Out-Null
    "minimized mstsc pid $($_.Id): $($_.MainWindowTitle)"
}

Step "controller files"
New-Item -ItemType Directory -Force C:\rd-ctl | Out-Null
Copy-Item -Recurse -Force ctl\* C:\rd-ctl\
icacls C:\rd-ctl /grant '*S-1-1-0:(OI)(CI)RX' | Out-Null
"controller exe: $((Get-Item C:\rd-ctl\rustdesk.exe).VersionInfo.FileVersion)"
Get-ChildItem "$env:ProgramFiles\RustDesk" -Filter rustdesk.exe | ForEach-Object { "host exe: $($_.VersionInfo.FileVersion)" }

Step "controller config"
$ctl = "C:\Users\$user\AppData\Roaming\RustDesk\config"
New-Item -ItemType Directory -Force $ctl | Out-Null
[IO.File]::WriteAllText("$ctl\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`n", $utf8)
# Before 1.3.8 a controller sends no files until "Enable file copy and paste" is on; its default
# comes from here. Newer controllers have it on by default.
[IO.File]::WriteAllText("$ctl\RustDesk_default.toml", "[options]`nenable_file_transfer = 'Y'`n", $utf8)

Step "agent in the controller session"
$shared = 'C:\e2e-shared'
New-Item -ItemType Directory -Force $shared | Out-Null
icacls $shared /grant '*S-1-1-0:(OI)(CI)M' | Out-Null
$py = (Get-Command python).Source
$act = New-ScheduledTaskAction -Execute $py -Argument "`"$PWD\e2e\i17581fix\agent.py`" $shared" -WorkingDirectory "$PWD\e2e\i17581fix"
$prn = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'e2e-agent' -Action $act -Principal $prn -Force | Out-Null
Start-ScheduledTask -TaskName 'e2e-agent'
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline -and -not (Test-Path "$shared\agent-ready.json")) { Start-Sleep 1 }
if (-not (Test-Path "$shared\agent-ready.json")) { throw "agent did not start: $((Get-ScheduledTaskInfo -TaskName 'e2e-agent').LastTaskResult)" }
Get-CimInstance Win32_Process -Filter "Name='python.exe'" | ForEach-Object { "python pid $($_.ProcessId) session $($_.SessionId)" }

Step "cases"
$ErrorActionPreference = 'Continue'
$env:RD_CTL = 'C:\rd-ctl\rustdesk.exe'
python e2e\i17581fix\drive.py $Label $out $shared $Dirs 2>&1 | Tee-Object "$out\drive.txt"
$code = $LASTEXITCODE
Remove-Item -Recurse -Force $shared -ErrorAction SilentlyContinue

Step "RustDesk log lines"
foreach ($d in "$sysRoot\log", "$env:APPDATA\RustDesk\log", "C:\Users\$user\AppData\Roaming\RustDesk\log") {
    if (Test-Path -LiteralPath $d) {
        # Only matching lines: the full logs carry the throwaway ID, and artifacts here are public.
        Get-ChildItem -LiteralPath $d -Recurse -File -Force | ForEach-Object {
            Select-String -LiteralPath $_.FullName -Pattern 'clip|Clip|cliprdr|file|File|format' |
                ForEach-Object { "$($_.Path.Substring($d.Length)): $($_.Line -replace '\b\d{9,10}\b', '<id>')" }
        }
    }
}
Step "file contents requests served, by dw_flags (1 = SIZE, 2 = RANGE)"
foreach ($d in "$sysRoot\log", "$env:APPDATA\RustDesk\log", "C:\Users\$user\AppData\Roaming\RustDesk\log") {
    if (Test-Path -LiteralPath $d) {
        $m = Get-ChildItem -LiteralPath $d -Recurse -File -Force |
            Select-String -Pattern 'server_file_contents_request called, conn_id .*? dw_flags (\d+)' |
            ForEach-Object { $_.Matches[0].Groups[1].Value }
        "${d}: " + (($m | Group-Object | ForEach-Object { "dw_flags $($_.Name): $($_.Count)" }) -join ', ')
    }
}
exit $code

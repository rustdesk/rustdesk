param([Parameter(Mandatory)] [ValidateSet('pr', 'base')] [string] $Variant, [int] $Attempts = 30, [int] $HostScale = 175)
# #17567 e2e with a real Flutter controller on windows-2022. The build is installed as the host
# (service, session 2). A throwaway account logs on through loopback RDP (session 1) and runs the
# same build as the controller, connecting to 127.0.0.1. fdrive.py drives it through agent.py.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Step "setup: variant=$Variant image=$env:ImageOS $env:ImageVersion source=$((Get-Content build\source-sha.txt -Raw).Trim())"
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

Step "host display like the reporter's: largest mode, $HostScale %"
# The reporter's host is 3840x2160 at 175 %; start RustDesk on a scaled display as large as this VM offers.
$ErrorActionPreference = 'Continue'
$p = (python e2e\pr17567\disp.py state | ConvertFrom-Json) | Where-Object { $_.primary }
Write-Output "primary before: $($p.mode) dpi $($p.dpi) modes $($p.modes -join ',')"
$best = $p.modes | Sort-Object { $w, $h = $_ -split 'x'; [int]$w * [int]$h } -Descending | Select-Object -First 1
python e2e\pr17567\disp.py set-mode $best
$p = (python e2e\pr17567\disp.py state | ConvertFrom-Json) | Where-Object { $_.primary }
$scale = [Math]::Min($HostScale, [int]$p.scale.max)
python e2e\pr17567\disp.py set-scale $scale
Start-Sleep 2
$p = (python e2e\pr17567\disp.py state | ConvertFrom-Json) | Where-Object { $_.primary }
Write-Output "primary now: $($p.mode) dpi $($p.dpi) scale $($p.scale | ConvertTo-Json -Compress)"
$ErrorActionPreference = 'Stop'

Step "install"
$p = Start-Process -FilePath (Resolve-Path build\rustdesk.exe) -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { Write-Output 'silent install still running after 240 s' }
Invoke-WebRequest -Uri https://github.com/rustdesk-org/rdev/releases/download/usbmmidd_v2/usbmmidd_v2.zip -OutFile usbmmidd_v2.zip
if ((Get-FileHash usbmmidd_v2.zip -Algorithm SHA256).Hash -ne '629b51e9944762bae73948171c65d09a79595cf4c771a82ebc003fbba5b24f51') { throw 'usbmmidd_v2.zip: SHA-256 mismatch' }
Expand-Archive usbmmidd_v2.zip -DestinationPath drv
Remove-Item -Path drv\usbmmidd_v2\Win32 -Recurse
Remove-Item -Path drv\usbmmidd_v2\deviceinstaller64.exe, drv\usbmmidd_v2\deviceinstaller.exe, drv\usbmmidd_v2\usbmmidd.bat
Copy-Item drv\usbmmidd_v2 "$env:ProgramFiles\RustDesk\usbmmidd_v2" -Recurse -Force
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
if (-not $session) { throw "no RDP session for $user (client exited: $($client.HasExited))" }
Write-Output "controller session: $session, host and job session: $((Get-Process -Id $PID).SessionId)"
Add-Type -Namespace E2e -Name User32 -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);'
Get-Process mstsc | Where-Object { $_.MainWindowHandle -ne 0 } | ForEach-Object {
    [E2e.User32]::ShowWindow($_.MainWindowHandle, 6) | Out-Null
    "minimized mstsc pid $($_.Id): $($_.MainWindowTitle)"
}

Step "controller config"
$ctl = "C:\Users\$user\AppData\Roaming\RustDesk\config"
New-Item -ItemType Directory -Force "$ctl\peers" | Out-Null
[IO.File]::WriteAllText("$ctl\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`n", $utf8)
# Ctrl+Alt+Shift+V toggles privacy mode 2 (shortcut action privacy_mode_2).
[IO.File]::WriteAllText("$ctl\RustDesk_local.toml", @"
[options]
keyboard-shortcuts = '{"enabled":true,"pass_through":false,"bindings":[{"action":"privacy_mode_2","mods":["primary","alt","shift"],"key":"v"}]}'
"@, $utf8)
# User defaults, which a new peer takes: fit the picture to the window, and the lowest frame rate
# allowed (5 fps), where the capture restart straddles activation more often.
[IO.File]::WriteAllText("$ctl\RustDesk_default.toml", @"
[options]
view_style = 'adaptive'
image_quality = 'custom'
custom_image_quality = '50'
custom-fps = '5'
"@, $utf8)

Step "agent in the controller session"
$shared = 'C:\e2e-shared'
New-Item -ItemType Directory -Force $shared | Out-Null
icacls $shared /grant '*S-1-1-0:(OI)(CI)M' | Out-Null
$py = (Get-Command python).Source
$act = New-ScheduledTaskAction -Execute $py -Argument "`"$PWD\e2e\pr17567\agent.py`" $shared" -WorkingDirectory "$PWD\e2e\pr17567"
$prn = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'e2e-agent' -Action $act -Principal $prn -Force | Out-Null
Start-ScheduledTask -TaskName 'e2e-agent'
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline -and -not (Test-Path "$shared\agent-ready.json")) { Start-Sleep 1 }
if (-not (Test-Path "$shared\agent-ready.json")) { throw "agent did not start: $((Get-ScheduledTaskInfo -TaskName 'e2e-agent').LastTaskResult)" }
Get-CimInstance Win32_Process -Filter "Name='python.exe'" | ForEach-Object { "python pid $($_.ProcessId) session $($_.SessionId)" }

Step "cases"
$ErrorActionPreference = 'Continue'
python e2e\pr17567\fdrive.py $Variant $out $shared $Attempts 2>&1 | Tee-Object "$out\fdrive.txt"
$code = $LASTEXITCODE
Remove-Item -Recurse -Force $shared -ErrorAction SilentlyContinue

Step "RustDesk log lines"
foreach ($d in "$sysRoot\log", "C:\Users\$user\AppData\Roaming\RustDesk\log") {
    if (Test-Path -LiteralPath $d) {
        # Only matching lines: the full logs carry the throwaway ID, and artifacts here are public.
        Get-ChildItem -LiteralPath $d -Recurse -File -Force | ForEach-Object {
            Select-String -LiteralPath $_.FullName -Pattern 'e2e: |custom_fps|peer config|privacy|Privacy|Display .* changed|Displays changed|Error of monitor|#displays=|switch due|switch to|shortcut' |
                Where-Object { $_.Line -notmatch 'handle_peer_info' } | ForEach-Object { "$($_.Filename): $($_.Line)" }
        }
    }
}
exit $code

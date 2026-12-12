param([Parameter(Mandatory)] [ValidateSet('pr', 'base')] [string] $Variant)
# #17567 e2e on windows-2022: install the build as a service, add the Amyuni driver files,
# then drive.py runs the privacy mode 2 cases over a direct-IP session to 127.0.0.1:21118.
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

Step "install"
$p = Start-Process -FilePath (Resolve-Path build\rustdesk.exe) -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { Write-Output 'silent install still running after 240 s' }
# A self-extracting package returns once it has started the extracted installer.
$deadline = (Get-Date).AddSeconds(240)
while ((Get-Date) -lt $deadline -and -not (Get-Service RustDesk -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
# The release workflow ships the Amyuni driver next to rustdesk.exe; this build lacks it.
Invoke-WebRequest -Uri https://github.com/rustdesk-org/rdev/releases/download/usbmmidd_v2/usbmmidd_v2.zip -OutFile usbmmidd_v2.zip
if ((Get-FileHash usbmmidd_v2.zip -Algorithm SHA256).Hash -ne '629b51e9944762bae73948171c65d09a79595cf4c771a82ebc003fbba5b24f51') { throw 'usbmmidd_v2.zip: SHA-256 mismatch' }
Expand-Archive usbmmidd_v2.zip -DestinationPath drv
Remove-Item -Path drv\usbmmidd_v2\Win32 -Recurse
Remove-Item -Path drv\usbmmidd_v2\deviceinstaller64.exe, drv\usbmmidd_v2\deviceinstaller.exe, drv\usbmmidd_v2\usbmmidd.bat
Copy-Item drv\usbmmidd_v2 "$env:ProgramFiles\RustDesk\usbmmidd_v2" -Recurse -Force
Get-Service RustDesk | Format-List Name, Status | Out-String | Write-Output

$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "pid $($_.ProcessId) session $($_.SessionId): $($_.CommandLine)" }
Write-Output "job session: $((Get-Process -Id $PID).SessionId)"
if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'RustDesk is not listening on 21118' }

# Text for the decoded frames; the window moves to the virtual display with privacy mode on.
$txt = "$out\sample.txt"
Set-Content $txt (1..40 | ForEach-Object { "Line $_ - The quick brown fox jumps over the lazy dog. 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ" })
Start-Process notepad.exe $txt
Start-Sleep 3

Step "cases"
# Windows PowerShell turns a native command's stderr into errors, which Stop would make fatal.
$ErrorActionPreference = 'Continue'
python e2e\pr17567\drive.py $Variant $out 2>&1 | Tee-Object "$out\drive.txt"
$code = $LASTEXITCODE

Step "RustDesk log lines"
foreach ($d in "$sysRoot\log", "$env:APPDATA\RustDesk\log") {
    if (Test-Path -LiteralPath $d) {
        # Only matching lines: the full logs carry the throwaway ID, and artifacts here are public.
        Get-ChildItem -LiteralPath $d -Recurse -File -Force | ForEach-Object {
            Select-String -LiteralPath $_.FullName -Pattern 'e2e: |test build: |privacy|Privacy|virtual display|ChangeDisplaySettings|Display .* changed|Displays changed|dxgi|gdi|Error of monitor|#displays=|switch due|switch to' |
                ForEach-Object { "$($_.Filename): $($_.Line)" }
        }
    }
}
exit $code

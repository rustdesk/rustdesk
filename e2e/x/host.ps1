# Windows host for the cross-machine tests: install the build, registered with a temporary OSS hbbs/hbbr
# on the maintainers' Linux test host (address in $env:RUNNER_TEMP\srv.txt, masked), run the L1 routed
# public source check, then write the encrypted ID and password for the Linux controller.
param([string] $Dir, [string] $Label)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$srv = Get-Content "$env:RUNNER_TEMP\srv.txt"
$ip, $key = $srv[0].Trim(), $srv[1].Trim()
$id = '' + (Get-Random -Minimum 100000000 -Maximum 999999999)
$pw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$id"
Write-Output "::add-mask::$pw"
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
foreach ($cfg in "$sysRoot\config", "$env:APPDATA\RustDesk\config") {
    New-Item -ItemType Directory -Force $cfg | Out-Null
    [IO.File]::WriteAllText("$cfg\RustDesk.toml", "id = '$id'`npassword = '$pw'`n", $utf8)
    [IO.File]::WriteAllText("$cfg\RustDesk2.toml", @"
[options]
custom-rendezvous-server = '${ip}:32416'
relay-server = '${ip}:32417'
key = '$key'
verification-method = 'use-permanent-password'
approve-mode = 'password'
"@, $utf8)
}
"Runner image: $env:ImageOS $env:ImageVersion; $Label = $(Get-Content "$Dir\SHA.txt")"
$p = Start-Process -FilePath "$Dir\rustdesk.exe" -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { 'silent install still running after 240 s' }
function Udp21119 { Get-NetUDPEndpoint -LocalPort 21119 -ErrorAction SilentlyContinue | ForEach-Object { (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).Name } }
function Wait-Udp { $d = (Get-Date).AddSeconds(150); while ((Get-Date) -lt $d -and -not ((Udp21119) -contains 'rustdesk')) { Start-Sleep 2 }; "UDP 21119 owner: $(Udp21119)" }
function Stop-Rd { sc.exe stop RustDesk | Out-Null; Start-Sleep 3; Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 3 }
Wait-Udp
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "rustdesk.exe pid $($_.ProcessId) session $($_.SessionId): $(($_.CommandLine -split ' ')[1])" }

'== L1: a discovery ping from a routed public address (the Linux test host, through this runner''s NAT)'
Stop-Rd
python -u "$PSScriptRoot\punch.py" punch $ip 32420 $Label
sc.exe start RustDesk | Out-Null
Wait-Udp
Start-Sleep 3
python -u "$PSScriptRoot\punch.py" go $ip 32420 $Label
Stop-Rd
python -u "$PSScriptRoot\punch.py" check $ip 32420 $Label
sc.exe start RustDesk | Out-Null
Wait-Udp
"interfaces: $((Get-NetIPAddress -AddressFamily IPv4 | ForEach-Object { "$($_.InterfaceAlias) $($_.IPAddress)/$($_.PrefixLength)" }) -join '; ')"

New-Item -ItemType Directory -Force cred | Out-Null
$me = [System.Security.Cryptography.RSA]::Create()
$me.ImportFromPem((Get-Content -Raw "$PSScriptRoot\me.pub.pem"))
$ct = $me.Encrypt([Text.Encoding]::UTF8.GetBytes("$id`n$pw`n"), [System.Security.Cryptography.RSAEncryptionPadding]::OaepSHA256)
[IO.File]::WriteAllText("$PWD\cred\cred.b64", [Convert]::ToBase64String($ct))
'credentials written (encrypted to the maintainer''s key)'

# L1 on a Windows responder: install the build (the LAN listener runs only on an installed host), then
# send discovery pings from this runner (private sources) and from a Windows container on a NAT network
# numbered with a public range (a non-private source inside one of the host's interface subnets).
param([string] $Dir, [string] $Label)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
$pw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 16)
Write-Output "::add-mask::$pw"
foreach ($cfg in "$sysRoot\config", "$env:APPDATA\RustDesk\config") {
    New-Item -ItemType Directory -Force $cfg | Out-Null
    [IO.File]::WriteAllText("$cfg\RustDesk.toml", "password = '$pw'`n", $utf8)
    [IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1'`n", $utf8)
}
"Runner image: $env:ImageOS $env:ImageVersion; $Label = $(Get-Content "$Dir\SHA.txt")"
$p = Start-Process -FilePath "$Dir\rustdesk.exe" -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { 'silent install still running after 240 s' }
function Udp21119 { Get-NetUDPEndpoint -LocalPort 21119 -ErrorAction SilentlyContinue | ForEach-Object { "$($_.LocalAddress):21119 pid $($_.OwningProcess) $((Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).Name)" } }
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Udp21119)) { Start-Sleep 3 }
'== responder'
Udp21119
Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object { "rustdesk.exe pid $($_.ProcessId) session $($_.SessionId): $(($_.CommandLine -split ' ')[1])" }
Get-ChildItem -Recurse -LiteralPath "$sysRoot\log" -Filter *.log -Force -ErrorAction SilentlyContinue | Select-String 'lan discovery listener' | Select-Object -Last 1 | ForEach-Object { '  ' + $_.Line.Substring(0, [Math]::Min(160, $_.Line.Length)) }
Get-NetFirewallProfile | ForEach-Object { "firewall $($_.Name): enabled=$($_.Enabled)" }
$primary = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1).IPv4Address.IPAddress
"primary IPv4: $primary"
$py = (Get-Command python).Source
$lan = $PSScriptRoot
function Ping-Here($case, $target, $bind = '0.0.0.0') { python -u "$lan\lanping.py" $case $target $bind }
'== pings from this runner (private and loopback sources)'
Ping-Here 'runner-private-unicast' $primary $primary
Ping-Here 'runner-private-broadcast' '255.255.255.255' $primary
Ping-Here 'runner-loopback-unicast' '127.0.0.1' '127.0.0.1'

'== NAT network numbered 203.0.113.0/24 (TEST-NET-3: public, not private/link-local/CGNAT/loopback)'
docker version --format 'docker server {{.Server.Version}} ({{.Server.Os}})'
docker network create -d nat --subnet 203.0.113.0/24 --gateway 203.0.113.1 rtpub
Start-Sleep 5
'host interfaces, IPv4 with prefix length (what GetAdaptersAddresses reports):'
Get-NetIPAddress -AddressFamily IPv4 | Sort-Object InterfaceAlias | ForEach-Object { "  $($_.InterfaceAlias): $($_.IPAddress)/$($_.PrefixLength) ($($_.PrefixOrigin))" }
$pyDir = Split-Path $py
$images = @('mcr.microsoft.com/windows/nanoserver:ltsc2022', 'mcr.microsoft.com/windows/servercore:ltsc2022')
$image = $null
foreach ($img in $images) {
    docker pull -q $img | Out-Null
    $t = docker run --rm --network rtpub --ip 203.0.113.20 --user ContainerAdministrator -v "${pyDir}:C:\py:ro" -v "${lan}:C:\lan:ro" $img C:\py\python.exe C:\lan\lanping.py probe 203.0.113.1 2>&1
    "container probe with ${img}: $t"
    if ("$t" -match '"case": "probe"') { $image = $img; break }
}
function Ping-Container($case, $target, $ip = '203.0.113.20') {
    docker run --rm --network rtpub --ip $ip --user ContainerAdministrator -v "${pyDir}:C:\py:ro" -v "${lan}:C:\lan:ro" $image C:\py\python.exe C:\lan\lanping.py $case $target 2>&1
}
if ($image) {
    "container image: $image"
    docker run --rm --network rtpub --ip 203.0.113.21 $image cmd /c ipconfig 2>&1 | Select-String 'IPv4|Subnet|Gateway' | ForEach-Object { "  container: $($_.Line.Trim())" }
    '== pings from the container (source 203.0.113.20, inside the host interface subnet 203.0.113.0/24)'
    Ping-Container 'public-lan-unicast' '203.0.113.1'
    Ping-Container 'public-lan-broadcast' '255.255.255.255'
    '== control: enable-lan-discovery N, then Y'
    & 'C:\Program Files\RustDesk\rustdesk.exe' --option enable-lan-discovery N | Out-Null
    Start-Sleep 4
    Ping-Container 'public-lan-unicast-off' '203.0.113.1'
    Ping-Here 'runner-private-unicast-off' $primary $primary
    & 'C:\Program Files\RustDesk\rustdesk.exe' --option enable-lan-discovery Y | Out-Null
    Start-Sleep 4
    Ping-Container 'public-lan-unicast-on-again' '203.0.113.1'
    Ping-Here 'runner-private-unicast-on-again' $primary $primary
} else {
    'no container could run the ping'
}
docker network rm rtpub | Out-Null

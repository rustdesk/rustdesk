# w2wpeer.ps1 <ready|collect>: issue #13566 Windows peer (nightly, installed service) behind the relay on the test
# host; peermon.exe is the focused window the controller types into.
param([string]$Phase, [string]$Secret, [string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $Out | Out-Null
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
$stop = Join-Path $env:RUNNER_TEMP 'peermon.stop'
function Log($m) { $t = (Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff'); "$t $m" | Tee-Object -Append "$Out\peer-steps.txt" }
if ($Phase -eq 'ready') {
  $l = [IO.File]::ReadAllLines($Secret); $ip = $l[0]; $key = $l[1]; $id = $l[2]; $pw = $l[3]
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  foreach ($cfg in "$sysRoot\config", "$env:APPDATA\RustDesk\config") {
    New-Item -ItemType Directory -Force $cfg | Out-Null
    [IO.File]::WriteAllText("$cfg\RustDesk.toml", "id = '$id'`npassword = '$pw'`n", $utf8)
    [IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '${ip}:31116'`nrelay-server = '${ip}:31117'`nkey = '$key'`nverification-method = 'use-permanent-password'`napprove-mode = 'password'`ndirect-server = 'Y'`nenable-hwcodec = 'N'`nenable-lan-discovery = 'N'`n", $utf8)
  }
  $mon = Join-Path $env:RUNNER_TEMP 'peermon.exe'
  & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /r:System.Windows.Forms.dll /r:System.Drawing.dll "/out:$mon" "$PSScriptRoot\peermon.cs" | Out-Host
  if (-not (Test-Path $mon)) { throw 'peermon build failed' }
  Log "install $(Split-Path -Leaf $Exe)"
  $p = Start-Process -FilePath $Exe -ArgumentList '--silent-install' -PassThru
  if (-not $p.WaitForExit(240000)) { Log 'silent install still running after 240 s' }
  $deadline = (Get-Date).AddSeconds(180)
  while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
  if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'RustDesk is not listening on 21118' }
  Get-ChildItem "$env:ProgramFiles\RustDesk" -Filter rustdesk.exe | ForEach-Object { Log "host exe: $($_.VersionInfo.FileVersion) sha256 $((Get-FileHash $_.FullName).Hash)" }
  Start-Process $mon -ArgumentList "$Out\peermon.txt", $stop | Out-Null
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $deadline -and -not (Select-String -Quiet -Pattern 'register_pk|Latency of' -Path "$sysRoot\log\server\*.log" -ErrorAction SilentlyContinue)) { Start-Sleep 3 }
  Start-Sleep 15
  Log 'peer ready'
} else {
  New-Item -ItemType File $stop | Out-Null
  Start-Sleep 3
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
  $g = [Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$Out\peer-end.png"); $g.Dispose(); $bmp.Dispose()
  & { foreach ($root in "$sysRoot\log", "$env:APPDATA\RustDesk\log") {
    Get-ChildItem -LiteralPath $root -Recurse -Force -Filter *.log -ErrorAction SilentlyContinue | ForEach-Object {
      $f = $_.FullName
      Select-String -LiteralPath $f -Pattern 'Connection opened|Connection closed|keyboard|register|Rendezvous|panicked|input' -ErrorAction SilentlyContinue |
        Select-Object -Last 150 | ForEach-Object { "$($f.Substring($root.Length)): $($_.Line -replace '\b\d{6,10}\b', '<n>' -replace '\b\d+\.\d+\.\d+\.\d+\b', '<ip>')" }
    }
  } } 2>&1 | Out-File -Encoding utf8 "$Out\peer-log-lines.txt"
  Log 'collected'
}

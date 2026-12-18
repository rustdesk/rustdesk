# Windows: one lock-after-session-end trial on a fresh runner (nothing unlocks it afterwards).
# usage: run.ps1 <dir with rustdesk.exe> <close|stall>
param([string]$Rel, [string]$Mode)
$ErrorActionPreference = 'Continue'
$env:RD_PW = -join ((1..16) | ForEach-Object { '0123456789abcdef'[(Get-Random -Maximum 16)] })
$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
Set-Content -Encoding ascii "$cfg\RustDesk.toml" "password = '$($env:RD_PW)'"
Set-Content -Encoding ascii "$cfg\RustDesk2.toml" "[options]`ndirect-server = 'Y'`ncustom-rendezvous-server = '127.0.0.1:1'"
$sid = (Get-Process -Id $PID).SessionId
function Locked { if (Get-Process LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sid }) { 1 } else { 0 } }
function Stamp { (Get-Date).ToUniversalTime().ToString('HH:mm:ss') }
"[$(Stamp)] session $sid, locked before start: $(Locked)"
(Get-FileHash "$Rel\rustdesk.exe").Hash
# Busy screen: a maximized console printing random text, so video keeps flowing.
$busy = 'mode con: cols=200 lines=60; $r = [Security.Cryptography.RandomNumberGenerator]::Create(); $b = New-Object byte[] 3000; while ($true) { $r.GetBytes($b); [Convert]::ToBase64String($b) }'
Start-Process powershell -WindowStyle Maximized -ArgumentList '-NoProfile', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($busy))
Start-Sleep 5
Start-Process -FilePath "$Rel\rustdesk.exe" -ArgumentList '--server'
for ($i = 0; $i -lt 60; $i++) {
  try { $c = New-Object Net.Sockets.TcpClient('127.0.0.1', 21118); $c.Close(); break } catch { Start-Sleep 1 }
}
Start-Sleep 3
"[$(Stamp)] listening after ${i}s, locked before the session: $(Locked)"
python e2e\probe.py $Mode
Start-Sleep 8
$l = Get-ChildItem -LiteralPath "$env:APPDATA\RustDesk\log" -Recurse -Force -Filter *.log -ErrorAction SilentlyContinue |
  Select-String -Pattern 'Connection closed' | Select-Object -Last 1
$line = if ($l) { $l.Line -replace '^.*Connection closed', 'Connection closed' } else { 'no close line' }
"RESULT windows mode=$Mode locked=$(Locked) | $line"
Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force

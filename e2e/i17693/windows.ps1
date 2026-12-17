# #17693 e2e driver: dead keys typed into another app while RustDesk camera / remote windows exist.
param([string]$Variant, [string]$Dir, [string]$Out, [string]$Cert, [string]$Scenarios = 'abcd')
$ErrorActionPreference = 'Stop'
$exe = (Get-ChildItem -LiteralPath $Dir -Recurse -Filter rustdesk.exe | Select-Object -First 1).FullName
New-Item -ItemType Directory -Force $Out | Out-Null
$openssl = 'C:\Program Files\Git\usr\bin\openssl.exe'

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
public static class W {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, UIntPtr e);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr e);
    public static void Tap(byte vk, byte scan) {
        keybd_event(vk, scan, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(80);
        keybd_event(vk, scan, 2, UIntPtr.Zero); System.Threading.Thread.Sleep(150);
    }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    public static List<string> List(HashSet<uint> pids) {
        var res = new List<string>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (pids.Contains(pid) && IsWindowVisible(h)) {
                var sb = new StringBuilder(256); GetWindowText(h, sb, 256);
                RECT r; GetWindowRect(h, out r);
                if (r.R - r.L > 150 && r.B - r.T > 100)
                    res.Add(h.ToInt64() + "|" + r.L + "|" + r.T + "|" + (r.R - r.L) + "|" + (r.B - r.T) + "|" + sb);
            }
            return true;
        }, IntPtr.Zero);
        return res;
    }
    public static void Click(int x, int y) {
        SetCursorPos(x, y); System.Threading.Thread.Sleep(150);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(80);
        mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
    public static void Shot(string path) {
        var b = System.Windows.Forms.Screen.PrimaryScreen.Bounds;
        using (var bmp = new Bitmap(b.Width, b.Height)) {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(b.Location, Point.Empty, b.Size);
            bmp.Save(path);
        }
    }
}
'@

$probeExe = Join-Path $env:RUNNER_TEMP 'deadkeyprobe.exe'
if (-not (Test-Path $probeExe)) {
    Add-Type -TypeDefinition (Get-Content -Raw "$PSScriptRoot\probe.cs") -ReferencedAssemblies System.Windows.Forms, System.Drawing -OutputAssembly $probeExe -OutputType WindowsApplication
}
$monExe = Join-Path $env:RUNNER_TEMP 'keymon.exe'
if (-not (Test-Path $monExe)) {
    Add-Type -TypeDefinition (Get-Content -Raw "$PSScriptRoot\keymon.cs") -ReferencedAssemblies System.Windows.Forms -OutputAssembly $monExe -OutputType WindowsApplication
}

function Encrypt($png) {
    & $openssl smime -encrypt -aes256 -binary -outform DER -in $png -out "$png.enc" $Cert
    if ($LASTEXITCODE -ne 0) { throw "encrypt failed: $png" }
    Remove-Item $png
}

function Shot($name) {
    $png = Join-Path $Out "$Variant-$name.png"
    [W]::Shot($png)
    Encrypt $png
}

$script:results = @()
function Probe($name) {
    $res = Join-Path $Out "$Variant-$name.txt"
    $png = Join-Path $Out "$Variant-$name-probe.png"
    $p = Start-Process -FilePath $probeExe -ArgumentList "`"$res`"", "`"$png`"" -PassThru
    if (-not $p.WaitForExit(60000)) { $p.Kill(); throw "probe $name timed out" }
    $r = (Get-Content -Raw $res).Trim() -replace "`r?`n", ' '
    Write-Host "PROBE $Variant $name :: $r"
    $script:results += "$name $r"
    Encrypt $png
}

function UiPids {
    $set = New-Object 'System.Collections.Generic.HashSet[uint32]'
    Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" |
        Where-Object { $_.CommandLine -notmatch '--server|--cm|--service' } |
        ForEach-Object { [void]$set.Add([uint32]$_.ProcessId) }
    , $set
}

function Windows { @([W]::List((UiPids))) }

function WaitNewWindow($before, $seconds) {
    $old = @($before | ForEach-Object { $_.Split('|')[0] })
    for ($i = 0; $i -lt $seconds * 2; $i++) {
        $new = @(Windows | Where-Object { $old -notcontains $_.Split('|')[0] })
        if ($new.Count -gt 0) { return $new[0] }
        Start-Sleep -Milliseconds 500
    }
    throw "no new RustDesk window within $seconds s"
}

function Fmt($w) { $f = $w.Split('|'); "at $($f[1]),$($f[2]) size $($f[3])x$($f[4]) title '$($f[5])'" }

function Stop-RD {
    Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 3
}

function Start-Peer($pw) {
    Stop-RD
    [void][W]::SetCursorPos(1010, 740)
    $root = Join-Path $env:APPDATA 'RustDesk'
    Remove-Item -Recurse -Force -LiteralPath $root -ErrorAction SilentlyContinue
    $cfg = Join-Path $root 'config'
    New-Item -ItemType Directory -Force $cfg | Out-Null
    Set-Content -Encoding ascii (Join-Path $cfg 'RustDesk.toml') "password = '$pw'"
    Set-Content -Encoding ascii (Join-Path $cfg 'RustDesk2.toml') "[options]`r`ndirect-server = 'Y'`r`ncustom-rendezvous-server = '127.0.0.1:1'`r`nenable-lan-discovery = 'N'`r`n"
    Start-Process -FilePath $exe -ArgumentList '--server'
    for ($i = 0; $i -lt 60; $i++) {
        if (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue) { break }
        Start-Sleep -Milliseconds 500
    }
    if (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) { throw 'peer not listening' }
    Start-Process -FilePath $exe
    $main = WaitNewWindow @() 40
    Write-Host "main window $(Fmt $main)"
    Start-Sleep 4
}

function Open($kind, $pw, $target = '127.0.0.1:21118') {
    $before = Windows
    Start-Process -FilePath $exe -ArgumentList "--$kind", $target, '--password', $pw
    $w = WaitNewWindow $before 40
    Write-Host "$kind window $(Fmt $w)"
    Start-Sleep 10
    $w
}

function EnterRemote($w) {
    $f = $w.Split('|')
    $x = [int]$f[1]; $y = [int]$f[2]; $cx = [int]$f[3]; $cy = [int]$f[4]
    # Focus through the tab bar, then move into the canvas so the page takes the keyboard.
    [W]::Click($x + [int]($cx / 2), $y + 12)
    Start-Sleep 1
    [void][W]::SetCursorPos($x + [int]($cx / 2), $y + [int]($cy * 0.6))
    Start-Sleep 3
}

function Sessions {
    $ui = UiPids
    @(Get-NetTCPConnection -RemotePort 21118 -State Established -ErrorAction SilentlyContinue | Where-Object { $ui.Contains([uint32]$_.OwningProcess) }).Count
}

$pw = -join ((1..16) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
Write-Host "variant $Variant, $((Get-Item $exe).VersionInfo.FileVersion)"

# A: the reporter's flow. Main window, a camera view, then the camera view closed.
if ($Scenarios -match 'a') {
Start-Peer $pw
Probe 'a0-main-window-only'
$cam = Open 'view-camera' $pw
Shot 'a1-camera-open-screen'
Write-Host "controller connections to the peer: $(Sessions)"
Probe 'a1-camera-open'
[void][W]::PostMessage([IntPtr][long]$cam.Split('|')[0], 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
Start-Sleep 6
Write-Host "after closing the camera: $((Windows).Count) window(s), $(Sessions) controller connection(s)"
Shot 'a2-camera-closed-screen'
Probe 'a2-camera-closed'
}

# B: a remote desktop window that has taken and released the keyboard, then a camera view.
if ($Scenarios -match 'b') {
Start-Peer $pw
$remote = Open 'connect' $pw
EnterRemote $remote
Probe 'b0-remote-window'
$cam = Open 'view-camera' $pw
Shot 'b1-remote-and-camera-screen'
Probe 'b1-remote-then-camera'
# Bring the remote window back from under the camera view.
[void][W]::ShowWindow([IntPtr][long]$cam.Split('|')[0], 6)
Start-Sleep 2
EnterRemote $remote
Probe 'b2-remote-focused-again'
Stop-RD
}

# C (outside this fix, for reference): remote desktop windows without any camera view.
if ($Scenarios -match 'c') {
Start-Peer $pw
$remote = Open 'connect' $pw
Probe 'c1-remote-window-never-entered'
EnterRemote $remote
Probe 'c2-remote-window-entered-and-left'
Start-Peer $pw
$failed = Open 'connect' $pw '127.0.0.1:21119'
Shot 'c3-failed-connection-screen'
[void][W]::PostMessage([IntPtr][long]$failed.Split('|')[0], 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
Start-Sleep 6
Write-Host "after closing the failed connection: $((Windows).Count) window(s)"
Probe 'c3-failed-connection-closed'
Stop-RD
}

function KeyStats($file, $t0, $t1) {
    $rows = @(Get-Content $file | ForEach-Object {
        $f = $_ -split ' '
        if ($f.Count -ge 6 -and [int64]$f[0] -ge $t0 -and [int64]$f[0] -le $t1 -and ($f[1] -eq '87' -or $f[2] -eq '76')) { "extra$($f[4])-$($f[5])" }
    })
    $g = @($rows | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" })
    Write-Host "D-KEYS $Variant F24 events seen by the earlier monitor hook while the remote window had focus: $($g -join ' ')"
    $script:results += "d-keys $($g -join ' ')"
}

function GrabLog {
    $hits = @(Get-ChildItem (Join-Path $env:APPDATA 'RustDesk\log') -Recurse -File -ErrorAction SilentlyContinue |
        Select-String -Pattern '\[grab\] (Run|Wait)' | ForEach-Object { $_.Line -replace '0x[0-9a-f]+', '0x..' })
    Write-Host "D-GRAB $Variant $($hits.Count) grab log line(s)"
    $hits | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" }
    $script:results += "d-grab-lines $($hits.Count)"
}

# D: a camera view first, then a remote desktop window of the same peer. A key monitor hook
# installed before RustDesk's shows whether the remote window still grabs keys (its hook
# swallows our press) and sends them (the peer injects them back with enigo's extra info 100).
if ($Scenarios -match 'd') {
    Start-Peer $pw
    $mon = Join-Path $Out "$Variant-d-keys.log"
    $stop = Join-Path $env:RUNNER_TEMP 'keymon.stop'
    Remove-Item $stop, "$mon.ready" -ErrorAction SilentlyContinue
    $monProc = Start-Process -FilePath $monExe -ArgumentList "`"$mon`"", "`"$stop`"" -PassThru
    for ($i = 0; $i -lt 20 -and -not (Test-Path "$mon.ready"); $i++) { Start-Sleep -Milliseconds 250 }
    Write-Host "key monitor hook: $(Get-Content "$mon.ready" -ErrorAction SilentlyContinue)"
    $cam = Open 'view-camera' $pw
    Probe 'd0-camera-only'
    $remote = Open 'connect' $pw
    EnterRemote $remote
    $t0 = [Environment]::TickCount
    for ($i = 0; $i -lt 3; $i++) { [W]::Tap(0x87, 0x76) }
    Start-Sleep 3
    $t1 = [Environment]::TickCount
    Shot 'd1-camera-then-remote-screen'
    Probe 'd1-camera-then-remote'
    Set-Content $stop 'stop'
    if (-not $monProc.WaitForExit(10000)) { $monProc.Kill() }
    KeyStats $mon $t0 $t1
    GrabLog
    Stop-RD
}

Set-Content -Encoding utf8 (Join-Path $Out "$Variant-summary.txt") ($script:results -join "`r`n")

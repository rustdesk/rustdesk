# w2wctl.ps1: issue #13566 / discussion #13568 (Right Shift stays down after Shift+Delete) and discussion #11364
# (Right Shift does nothing), Windows controller (nightly) -> Windows peer runner through the relay, Input source 1
# and 2. A physical keyboard with Num Lock off wraps a gray key pressed with Shift held in fake Shift events
# (extended scan code 0x36 / 0x2A, VK_RSHIFT / VK_LSHIFT); the RDF / LDF cases inject them the same way.
param([string]$Secret, [string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$lines = [IO.File]::ReadAllLines($Secret)
$relayIp = $lines[0]; $relayKey = $lines[1]; $peerId = $lines[2]; $peerPw = $lines[3]
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class W {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hh, bool r);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
}
"@
function Log($m) { $t = (Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff'); "$t $m" | Tee-Object -Append "$Out\timeline.txt" }
function Shot($name) {
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
  $g = [Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$Out\$name.png"); $g.Dispose(); $bmp.Dispose()
}
function Ms($n) { Start-Sleep -Milliseconds $n }
# Scan codes keep left and right Alt apart; 1 = extended (Right Alt), 2 = key up.
$Keys = @{ LAlt = @(0xA4, 0x38, 0); RAlt = @(0xA5, 0x38, 1); A = @(0x41, 0x1E, 0); B = @(0x42, 0x30, 0); Esc = @(0x1B, 0x01, 0); Ret = @(0x0D, 0x1C, 0)
  LCtrl = @(0xA2, 0x1D, 0); RCtrl = @(0xA3, 0x1D, 1); LShift = @(0xA0, 0x2A, 0); RShift = @(0xA1, 0x36, 0); Q = @(0x51, 0x10, 0); X = @(0x58, 0x2D, 0); M = @(0x4D, 0x32, 0)
  H = @(0x48, 0x23, 0); E = @(0x45, 0x12, 0); L = @(0x4C, 0x26, 0); O = @(0x4F, 0x18, 0); Sp = @(0x20, 0x39, 0); W = @(0x57, 0x11, 0); R = @(0x52, 0x13, 0); D = @(0x44, 0x20, 0)
  N1 = @(0x31, 0x02, 0); N2 = @(0x32, 0x03, 0); N3 = @(0x33, 0x04, 0)
  Del = @(0x2E, 0x53, 1); FakeR = @(0xA1, 0x36, 1); FakeL = @(0xA0, 0x2A, 1) }
function KD($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2], [UIntPtr]::Zero); Log "down $name" }
function KU($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2] -bor 2, [UIntPtr]::Zero); Log "up $name" }
function Tap($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2], [UIntPtr]::Zero); Ms 60; [W]::keybd_event($v[0], $v[1], $v[2] -bor 2, [UIntPtr]::Zero); Log "tap $name" }
function Click($p, $what) { [W]::SetCursorPos($p[0], $p[1]) | Out-Null; Ms 100; [W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Ms 80; [W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Log "click $what" }
function FindWin($match) {
  $script:found = [IntPtr]::Zero
  [W]::EnumWindows({ param($h, $l)
    if ([W]::IsWindowVisible($h)) {
      $t = New-Object Text.StringBuilder 256; [W]::GetWindowText($h, $t, 256) | Out-Null
      if (& $match $t.ToString() $h) { $script:found = $h; return $false }
    }
    $true }, [IntPtr]::Zero) | Out-Null
  $script:found
}


$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '${relayIp}:31116'`nrelay-server = '${relayIp}:31117'`nkey = '$relayKey'`nenable-lan-discovery = 'N'`n")
$sb = [Windows.Forms.Screen]::PrimaryScreen.Bounds
function Session($src) {
  for ($try = 1; $try -le 3; $try++) {
    Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 3
    [IO.File]::WriteAllText("$cfg\RustDesk_local.toml", "[options]`ninput-source = '$src'`nenable-check-update = 'N'`n")
    Start-Process $Exe -ArgumentList '--connect', $peerId, '--password', $peerPw | Out-Null
    Start-Sleep 50
    $script:rd = FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW' }
    if ($script:rd -ne [IntPtr]::Zero) { break }
    Log "session [$src] try $($try) - no session window"
    Shot "noconnect-$try"
  }
  [W]::ShowWindow($script:rd, 1) | Out-Null
  [W]::MoveWindow($script:rd, 0, 0, [int]($sb.Width * 0.7), [int]($sb.Height * 0.92), $true) | Out-Null
  Start-Sleep 3
  $r = New-Object W+RECT; [W]::GetWindowRect($script:rd, [ref]$r) | Out-Null
  $script:img = @([int](($r.Left + $r.Right) / 2), [int](($r.Top + $r.Bottom) / 2 + 20))
  $tt = New-Object Text.StringBuilder 256; [W]::GetWindowText($script:rd, $tt, 256) | Out-Null
  Log "session [$src] rd=$($script:rd -ne [IntPtr]::Zero) title-has-id=$($tt.ToString().Contains($peerId)) $($r.Left),$($r.Top),$($r.Right),$($r.Bottom)"
  Shot "session-$($src -replace ' ', '')"
  Click $script:img 'session'; Ms 1500; Click $script:img 'session again'; Ms 1500; Tap Ret; Ms 1200
}
# After Shift+Delete: Return answers the confirm (Yes) if it opened, then m shows whether Shift is still down.
function AfterDel() { Ms 1200; Log 'Return for the confirm'; Tap Ret; Ms 1200; Log 'type m'; Tap M; Ms 900; Tap Ret; Ms 900 }
foreach ($src in 'Input source 1', 'Input source 2') {
  Session $src
  foreach ($i in 1, 2) {
    Log "== RD right Shift+Delete, no fake shifts (Num Lock on) [$src r$i]"
    KD RShift; Ms 150; KD Del; Ms 90; KU Del; Ms 150; KU RShift; AfterDel
    Log "== RDF right Shift+Delete, fake shifts around Delete (Num Lock off) [$src r$i]"
    KD RShift; Ms 150; KU FakeR; Ms 20; KD Del; Ms 90; KU Del; Ms 20; KD FakeR; Ms 150; KU RShift; AfterDel
    Log "== LD left Shift+Delete, no fake shifts (Num Lock on) [$src r$i]"
    KD LShift; Ms 150; KD Del; Ms 90; KU Del; Ms 150; KU LShift; AfterDel
    Log "== LDF left Shift+Delete, fake shifts around Delete (Num Lock off) [$src r$i]"
    KD LShift; Ms 150; KU FakeL; Ms 20; KD Del; Ms 90; KU Del; Ms 20; KD FakeL; Ms 150; KU LShift; AfterDel
    Log "== RS right Shift+m [$src r$i]"
    KD RShift; Ms 150; Tap M; Ms 150; KU RShift; Ms 900; Tap Ret; Ms 900
  }
  Shot "end-$($src -replace ' ', '')"
}
Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
Log '== end'

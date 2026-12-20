# win.ps1: post-merge keyboard smoke, Windows controller (Input source 2, KeyEvent path) against the Linux peer (de layout).
param([string]$Secret, [string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$lines = [IO.File]::ReadAllLines($Secret)
$hostIp, $hostPort = $lines[0].Split(':'); $hostPw = $lines[1]
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n$hostIp smoke-host.test"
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
  N1 = @(0x31, 0x02, 0); N2 = @(0x32, 0x03, 0); N3 = @(0x33, 0x04, 0) }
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
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`nenable-lan-discovery = 'N'`n")
[IO.File]::WriteAllText("$cfg\RustDesk_local.toml", "[options]`ninput-source = 'Input source 2'`nenable-check-update = 'N'`n")
$np = Start-Process notepad.exe -PassThru
Start-Process $Exe -ArgumentList '--connect', "smoke-host.test:$hostPort", '--password', $hostPw | Out-Null
Start-Sleep 45
$sb = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$rd = FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW' -and $t -like '*smoke-host*' }
if ($rd -eq [IntPtr]::Zero) { $rd = FindWin { param($t, $h) $t -like '*Remote Desktop*' } }
if ($rd -eq [IntPtr]::Zero) { $rd = FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW' -and $t -ne 'RustDesk' } }
FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; if ($c.ToString() -like 'FLUTTER*') { Log "window [$c] '$t'" | Out-Null }; $false } | Out-Null
$nw = (Get-Process -Id $np.Id).MainWindowHandle
Log "screen $($sb.Width)x$($sb.Height) rd=$($rd -ne [IntPtr]::Zero) notepad=$($nw -ne [IntPtr]::Zero)"
[W]::ShowWindow($rd, 1) | Out-Null
$rw = [int]($sb.Width * 0.62); $rh = [int]($sb.Height * 0.92)
[W]::MoveWindow($rd, 0, 0, $rw, $rh, $true) | Out-Null
[W]::MoveWindow($nw, [int]($sb.Width * 0.66), [int]($sb.Height * 0.15), [int]($sb.Width * 0.32), [int]($sb.Height * 0.5), $true) | Out-Null
Start-Sleep 3
$r = New-Object W+RECT; [W]::GetWindowRect($rd, [ref]$r) | Out-Null
$img = @([int](($r.Left + $r.Right) / 2), [int](($r.Top + $r.Bottom) / 2 + 20))
$n = New-Object W+RECT; [W]::GetWindowRect($nw, [ref]$n) | Out-Null
$pad = @([int](($n.Left + $n.Right) / 2), [int](($n.Top + $n.Bottom) / 2))
Log "rd=$($r.Left),$($r.Top),$($r.Right),$($r.Bottom) notepad=$($n.Left),$($n.Top),$($n.Right),$($n.Bottom)"
Shot 'session'

function TypeAb() { Log 'type ab'; Tap A; Ms 150; Tap B; Ms 1500 }
function Back() { Click $img 'back into the session'; Ms 1500 }
function Clean() { Log '== cleanup'; Click $img 'session'; Ms 400; Tap LAlt; Ms 200; Tap RAlt; Ms 300; Tap Ret; Ms 1500 }
function Combo($mod, $k) { KD $mod; Ms 120; Tap $k; Ms 120; KU $mod; Ms 300 }
function TypeText() { Log 'type Hello World 123!'; Combo LShift H; foreach ($k in 'E','L','L','O','Sp') { Tap $k; Ms 120 }; Combo LShift W; foreach ($k in 'O','R','L','D','Sp','N1','N2','N3') { Tap $k; Ms 120 }; Combo LShift N1; Tap Ret; Ms 1500 }
Log '== start'; Click $img 'session'; Ms 2000; Tap Ret; Ms 1500
Log '== T1 type text'; TypeText
Log '== T2 Ctrl/Alt/Shift combos'; Combo LCtrl X; Combo LAlt X; Combo LShift X; Tap Ret; Ms 1500
Log '== G1 AltGr+Q twice, AltGr+E (de peer: @@ and euro sign)'; Combo RAlt Q; Combo RAlt Q; Combo RAlt E; Tap Ret; Ms 1500
Shot 'typed'
foreach ($i in 1, 2) {
  Log "== W1 both Alt keys held, focus moves to Notepad [r$i]"
  KD LAlt; Ms 300; KD RAlt; Ms 400; Click $pad 'notepad'; Ms 800; KU RAlt; Ms 200; KU LAlt; Ms 300; Tap Esc; Ms 500; Back; TypeAb
  Clean
  Log "== W2 Left Alt held, Right Alt tapped, focus moves to Notepad [r$i]"
  KD LAlt; Ms 300; KD RAlt; Ms 200; KU RAlt; Ms 300; Click $pad 'notepad'; Ms 800; KU LAlt; Ms 300; Tap Esc; Ms 500; Back; TypeAb
  Clean
}
foreach ($m in 'LCtrl', 'RCtrl', 'LShift', 'RShift', 'LAlt', 'RAlt') {
  Log "== MF $m held, focus moves to Notepad, released there"
  KD $m; Ms 300; Click $pad 'notepad'; Ms 800; KU $m; Ms 300; Tap Esc; Ms 500; Back; Log 'type m'; Tap M; Ms 1500
}
Log '== T1 again'; TypeText
Shot 'end'
Log '== end'

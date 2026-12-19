# win.ps1: Windows controller (Input source 2) against the Linux peer. Focus moves to Notepad and back.
param([string]$Secret, [string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$lines = [IO.File]::ReadAllLines($Secret)
$hostIp, $hostPort = $lines[0].Split(':'); $hostPw = $lines[1]
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n$hostIp ralt-host.test"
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
$Keys = @{ LAlt = @(0xA4, 0x38, 0); RAlt = @(0xA5, 0x38, 1); A = @(0x41, 0x1E, 0); B = @(0x42, 0x30, 0); Esc = @(0x1B, 0x01, 0); Ret = @(0x0D, 0x1C, 0) }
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
Start-Process $Exe -ArgumentList '--connect', "ralt-host.test:$hostPort", '--password', $hostPw | Out-Null
Start-Sleep 45
$sb = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$rd = FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW' -and $t -like '*ralt-host*' }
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
Log '== start'; Click $img 'session'; Ms 2000; Tap Ret; Ms 1500
foreach ($i in 1, 2) {
  Log "== W1 both Alt keys held, focus moves to Notepad [r$i]"
  KD LAlt; Ms 300; KD RAlt; Ms 400; Click $pad 'notepad'; Ms 800; KU RAlt; Ms 200; KU LAlt; Ms 300; Tap Esc; Ms 500; Back; TypeAb
  Shot "w1-r$i"; Clean
  Log "== W2 Left Alt held, Right Alt tapped, focus moves to Notepad [r$i]"
  KD LAlt; Ms 300; KD RAlt; Ms 200; KU RAlt; Ms 300; Click $pad 'notepad'; Ms 800; KU LAlt; Ms 300; Tap Esc; Ms 500; Back; TypeAb
  Shot "w2-r$i"; Clean
  Log "== W0 Left Alt only, focus moves to Notepad [r$i]"
  KD LAlt; Ms 300; Click $pad 'notepad'; Ms 800; KU LAlt; Ms 300; Tap Esc; Ms 500; Back; TypeAb
  Shot "w0-r$i"; Clean
}
Log '== end'

# win.ps1 (shift0): Windows controller types into the Linux peer's terminal; finds where capitals lose Shift.
param([string]$Secret, [string]$Rd, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$lines = [IO.File]::ReadAllLines($Secret)
$hostIp, $hostPort = $lines[0].Split(':'); $hostPw = $lines[1]
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n$hostIp korder-host.test"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Diagnostics; using System.Runtime.InteropServices; using System.Text; using System.Threading;
public static class W {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  static readonly byte[] SC = {0x1E,0x30,0x2E,0x20,0x12,0x21,0x22,0x23,0x17,0x24,0x25,0x26,0x32,0x31,0x18,0x19,0x10,0x13,0x1F,0x14,0x16,0x2F,0x11,0x2D,0x15,0x2C};
  static void Wait(double ms) { if (ms <= 0) return; var sw = Stopwatch.StartNew(); while (sw.Elapsed.TotalMilliseconds < ms) { } }
  static void Ev(byte vk, byte sc, bool up, double gap) { keybd_event(vk, sc, up ? 2u : 0u, UIntPtr.Zero); Wait(gap); }
  // Same event order as xdotool type: Shift down, letter down, letter up, Shift up; gap ms after every event.
  public static void Type(string s, double gap) {
    foreach (char c in s) {
      bool upper = char.IsUpper(c); int i = char.ToLower(c) - 'a';
      byte vk = (byte)(0x41 + i), sc = SC[i];
      if (upper) Ev(0xA0, 0x2A, false, gap);
      Ev(vk, sc, false, gap); Ev(vk, sc, true, gap);
      if (upper) Ev(0xA0, 0x2A, true, gap);
    }
  }
  // A PowerShell callback for EnumWindows throws on the hosted runner, so match in C#.
  public static IntPtr FindRd(string part) {
    IntPtr found = IntPtr.Zero, any = IntPtr.Zero;
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var t = new StringBuilder(256); GetWindowText(h, t, 256);
      if (t.ToString().Contains(part)) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found != IntPtr.Zero ? found : any;
  }
  // Auto-type style: a capital's Shift down, letter down/up and Shift up with `intra` ms between them,
  // then `inter` ms before the next character (KeePassXC virtual mode: intra 0, inter 25 by default).
  public static void TypeChars(string s, double intra, double inter) {
    foreach (char c in s) {
      bool upper = char.IsUpper(c); int i = char.ToLower(c) - 'a';
      byte vk = (byte)(0x41 + i), sc = SC[i];
      if (upper) Ev(0xA0, 0x2A, false, intra);
      Ev(vk, sc, false, intra); Ev(vk, sc, true, upper ? intra : 0);
      if (upper) Ev(0xA0, 0x2A, true, 0);
      Wait(inter);
    }
  }
  public static void Enter() { keybd_event(0x0D, 0x1C, 0, UIntPtr.Zero); Thread.Sleep(40); keybd_event(0x0D, 0x1C, 2, UIntPtr.Zero); }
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
function Click($x, $y) { [W]::SetCursorPos($x, $y) | Out-Null; Ms 100; [W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Ms 80; [W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero) }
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
function Cls($h) { $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() }

$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`nenable-lan-discovery = 'N'`n")
$text = 'AbCdEfGhIjKlMnOpQrStUvWxYz'

function Pass($s, $b, $r, $i, [scriptblock]$type) {
  Log "== FT $s [$s-map-$b-$r-$i]"; Ms 1000
  & $type; Ms 300; [W]::Enter(); Ms 1500
}
function Session($b, $src, $r, [scriptblock]$plan) {
  [IO.File]::WriteAllText("$cfg\RustDesk_local.toml", "[options]`ninput-source = 'Input source $src'`nenable-check-update = 'N'`n")
  Log "== session $b IS$src r$r"
  Start-Process "$Rd\base\rustdesk.exe" -ArgumentList '--connect', "korder-host.test:$hostPort", '--password', $hostPw | Out-Null
  Start-Sleep 40
  $rd = [W]::FindRd('korder-host')
  Log "window found=$($rd -ne [IntPtr]::Zero)"
  if ($rd -ne [IntPtr]::Zero) {
    [W]::ShowWindow($rd, 3) | Out-Null; [W]::SetForegroundWindow($rd) | Out-Null; Start-Sleep 3
    $w = New-Object W+RECT; [W]::GetWindowRect($rd, [ref]$w) | Out-Null
    Click ([int](($w.Left + $w.Right) / 2)) ([int](($w.Top + $w.Bottom) / 2 + 20)); Ms 1500
  }
  [W]::Enter(); Ms 1500
  Shot "$b-is$src-r$r-start"
  & $plan
  Shot "$b-is$src-r$r-end"
  Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 6
}
function Ev($s, $n, $b, $r, $gap) { foreach ($i in 1..$n) { Pass $s $b $r $i { [W]::Type($text, $gap) } } }
function Ch($s, $n, $b, $r, $inter) { foreach ($i in 1..$n) { Pass $s $b $r $i { [W]::TypeChars($text, 0, $inter) } } }
Log "== start screen $([Windows.Forms.Screen]::PrimaryScreen.Bounds.Width)x$([Windows.Forms.Screen]::PrimaryScreen.Bounds.Height)"
Session 'base' 2 1 {
  Ev 'e0' 4 'base' 1 0; Ev 'e1' 6 'base' 1 1; Ev 'e2' 6 'base' 1 2; Ev 'e5' 6 'base' 1 5; Ev 'e10' 6 'base' 1 10
  Ch 'c10' 6 'base' 1 10; Ch 'c25' 6 'base' 1 25; Ch 'c50' 6 'base' 1 50; Ch 'c200' 3 'base' 1 200
}
Session 'is1' 1 1 { Ev 'e0' 4 'is1' 1 0; Ch 'c25' 6 'is1' 1 25 }
Session 'base' 2 2 { Ch 'c25' 6 'base' 2 25; Ch 'c200' 3 'base' 2 200; Ev 'e2' 6 'base' 2 2 }
Log '== end'

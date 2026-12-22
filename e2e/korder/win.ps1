# win.ps1 (is2raw): Windows controller, Input source 2: master (base) vs raw key events in map mode (pr).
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
  // One key alone: down, then up 40 ms later; `ext` sets KEYEVENTF_EXTENDEDKEY.
  public static void Key(byte vk, byte sc, bool ext) {
    uint f = ext ? 1u : 0u;
    keybd_event(vk, sc, f, UIntPtr.Zero); Thread.Sleep(40); keybd_event(vk, sc, f | 2u, UIntPtr.Zero); Thread.Sleep(120);
  }
  [DllImport("user32.dll", SetLastError = true)] static extern IntPtr CreateDesktop(string n, IntPtr d, IntPtr m, uint f, uint a, IntPtr sa);
  [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenDesktop(string n, uint f, bool i, uint a);
  [DllImport("user32.dll", SetLastError = true)] static extern bool SwitchDesktop(IntPtr h);
  [DllImport("user32.dll", SetLastError = true)] static extern bool SetThreadDesktop(IntPtr h);
  [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  // Ctrl+Alt+Del's desktop switch: the releases happen on another input desktop.
  public static string Sas() {
    IntPtr def = OpenDesktop("Default", 0, false, 0x10000000);
    IntPtr d = CreateDesktop("e2esas", IntPtr.Zero, IntPtr.Zero, 0, 0x10000000, IntPtr.Zero);
    if (d == IntPtr.Zero) return "create " + Marshal.GetLastWin32Error();
    string r = "";
    var t = new Thread(() => {
      if (!SetThreadDesktop(d)) { r = "setthread " + Marshal.GetLastWin32Error(); return; }
      if (!SwitchDesktop(d)) { r = "switch " + Marshal.GetLastWin32Error(); return; }
      Thread.Sleep(1000);
      keybd_event(0xA4, 0x38, 2, UIntPtr.Zero); Thread.Sleep(60);
      keybd_event(0xA2, 0x1D, 2, UIntPtr.Zero); Thread.Sleep(1000);
      r = "ok";
    });
    t.Start(); t.Join();
    bool back = SwitchDesktop(def);
    CloseDesktop(d);
    return r + " back=" + back;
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
  Log "== FT $s [$s-$script:mode-$b-$r-$i]"; Ms 1000
  & $type; Ms 300; [W]::Enter(); Ms 1500
}
function Focus {
  $rd = [W]::FindRd('korder-host')
  if ($rd -ne [IntPtr]::Zero) {
    [W]::ShowWindow($rd, 3) | Out-Null; [W]::SetForegroundWindow($rd) | Out-Null; Start-Sleep 3
    $w = New-Object W+RECT; [W]::GetWindowRect($rd, [ref]$w) | Out-Null
    Click ([int](($w.Left + $w.Right) / 2)) ([int](($w.Top + $w.Bottom) / 2 + 20)); Ms 1500
  }
  $rd -ne [IntPtr]::Zero
}
$peerCfg = "$cfg\peers\base64_" + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("korder-host.test:$hostPort")) + '.toml'
New-Item -ItemType Directory -Force "$cfg\peers" | Out-Null
function Session($exe, $b, $src, $mode, $r, [scriptblock]$plan) {
  $script:mode = $mode
  [IO.File]::WriteAllText("$cfg\RustDesk_local.toml", "[options]`ninput-source = 'Input source $src'`nenable-check-update = 'N'`n")
  [IO.File]::WriteAllText($peerCfg, "keyboard_mode = '$mode'`n")
  Log "== session $b IS$src $mode r$r ($exe)"
  Start-Process "$Rd\$exe\rustdesk.exe" -ArgumentList '--connect', "korder-host.test:$hostPort", '--password', $hostPw | Out-Null
  Start-Sleep 40
  Log "window found=$(Focus)"
  [W]::Enter(); Ms 1500
  Shot "$b-is$src-$mode-r$r-start"
  & $plan
  Shot "$b-is$src-$mode-r$r-end"
  Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 6
  Log "peer config: $((Get-Content $peerCfg -ErrorAction SilentlyContinue | Select-String keyboard_mode) -join ' ')"
}
function Ev($s, $n, $b, $r, $gap) { foreach ($i in 1..$n) { Pass $s $b $r $i { [W]::Type($text, $gap) } } }
function Ch($s, $n, $b, $r, $inter) { foreach ($i in 1..$n) { Pass $s $b $r $i { [W]::TypeChars($text, 0, $inter) } } }
# name, VK, scan code, extended. Toggles are pressed twice to restore their state.
$keys = @(
  @('Escape',0x1B,0x01,0), @('F1',0x70,0x3B,0), @('F2',0x71,0x3C,0), @('F3',0x72,0x3D,0), @('F4',0x73,0x3E,0),
  @('F5',0x74,0x3F,0), @('F6',0x75,0x40,0), @('F7',0x76,0x41,0), @('F8',0x77,0x42,0), @('F9',0x78,0x43,0),
  @('F10',0x79,0x44,0), @('F11',0x7A,0x57,0), @('F12',0x7B,0x58,0),
  @('Backquote',0xC0,0x29,0), @('Digit1',0x31,0x02,0), @('Digit2',0x32,0x03,0), @('Digit3',0x33,0x04,0),
  @('Digit4',0x34,0x05,0), @('Digit5',0x35,0x06,0), @('Digit6',0x36,0x07,0), @('Digit7',0x37,0x08,0),
  @('Digit8',0x38,0x09,0), @('Digit9',0x39,0x0A,0), @('Digit0',0x30,0x0B,0), @('Minus',0xBD,0x0C,0),
  @('Equal',0xBB,0x0D,0), @('Backspace',0x08,0x0E,0), @('Tab',0x09,0x0F,0),
  @('KeyQ',0x51,0x10,0), @('KeyW',0x57,0x11,0), @('KeyE',0x45,0x12,0), @('KeyR',0x52,0x13,0), @('KeyT',0x54,0x14,0),
  @('KeyY',0x59,0x15,0), @('KeyU',0x55,0x16,0), @('KeyI',0x49,0x17,0), @('KeyO',0x4F,0x18,0), @('KeyP',0x50,0x19,0),
  @('BracketLeft',0xDB,0x1A,0), @('BracketRight',0xDD,0x1B,0), @('Backslash',0xDC,0x2B,0),
  @('CapsLock',0x14,0x3A,0), @('CapsLock',0x14,0x3A,0),
  @('KeyA',0x41,0x1E,0), @('KeyS',0x53,0x1F,0), @('KeyD',0x44,0x20,0), @('KeyF',0x46,0x21,0), @('KeyG',0x47,0x22,0),
  @('KeyH',0x48,0x23,0), @('KeyJ',0x4A,0x24,0), @('KeyK',0x4B,0x25,0), @('KeyL',0x4C,0x26,0),
  @('Semicolon',0xBA,0x27,0), @('Quote',0xDE,0x28,0), @('Enter',0x0D,0x1C,0),
  @('ShiftLeft',0xA0,0x2A,0), @('IntlBackslash',0xE2,0x56,0),
  @('KeyZ',0x5A,0x2C,0), @('KeyX',0x58,0x2D,0), @('KeyC',0x43,0x2E,0), @('KeyV',0x56,0x2F,0), @('KeyB',0x42,0x30,0),
  @('KeyN',0x4E,0x31,0), @('KeyM',0x4D,0x32,0), @('Comma',0xBC,0x33,0), @('Period',0xBE,0x34,0), @('Slash',0xBF,0x35,0),
  @('ShiftRight',0xA1,0x36,0), @('ControlLeft',0xA2,0x1D,0), @('AltLeft',0xA4,0x38,0), @('Space',0x20,0x39,0),
  @('AltRight',0xA5,0x38,1), @('ContextMenu',0x5D,0x5D,1), @('ControlRight',0xA3,0x1D,1),
  @('PrintScreen',0x2C,0x37,1), @('ScrollLock',0x91,0x46,0), @('ScrollLock',0x91,0x46,0), @('Pause',0x13,0x45,0),
  @('Insert',0x2D,0x52,1), @('Home',0x24,0x47,1), @('PageUp',0x21,0x49,1), @('Delete',0x2E,0x53,1),
  @('End',0x23,0x4F,1), @('PageDown',0x22,0x51,1), @('ArrowUp',0x26,0x48,1), @('ArrowLeft',0x25,0x4B,1),
  @('ArrowDown',0x28,0x50,1), @('ArrowRight',0x27,0x4D,1),
  @('NumLock',0x90,0x45,1), @('NumLock',0x90,0x45,1), @('NumpadDivide',0x6F,0x35,1), @('NumpadMultiply',0x6A,0x37,0),
  @('NumpadSubtract',0x6D,0x4A,0), @('Numpad7',0x67,0x47,0), @('Numpad8',0x68,0x48,0), @('Numpad9',0x69,0x49,0),
  @('NumpadAdd',0x6B,0x4E,0), @('Numpad4',0x64,0x4B,0), @('Numpad5',0x65,0x4C,0), @('Numpad6',0x66,0x4D,0),
  @('Numpad1',0x61,0x4F,0), @('Numpad2',0x62,0x50,0), @('Numpad3',0x63,0x51,0), @('NumpadEnter',0x0D,0x1C,1),
  @('Numpad0',0x60,0x52,0), @('NumpadDecimal',0x6E,0x53,0)
)
function Sweep($b, $r) {
  foreach ($k in $keys) { Log "== KS $($k[0]) [ks-$script:mode-$b-$r]"; Ms 250; [W]::Key([byte]$k[1], [byte]$k[2], [bool]$k[3]) }
  # Combos: press in order, release in reverse.
  $combos = @(
    @('Ctrl+A', @(0xA2,0x1D,0), @(0x41,0x1E,0)),
    @('Ctrl+Shift+Left', @(0xA2,0x1D,0), @(0xA0,0x2A,0), @(0x25,0x4B,1)),
    @('Shift+End', @(0xA0,0x2A,0), @(0x23,0x4F,1)),
    @('RCtrl+A', @(0xA3,0x1D,1), @(0x41,0x1E,0)),
    @('Alt+Shift', @(0xA4,0x38,0), @(0xA0,0x2A,0))
  )
  foreach ($c in $combos) {
    Log "== KS $($c[0]) [ks-$script:mode-$b-$r]"; Ms 250
    $ks = $c[1..($c.Count - 1)]
    foreach ($k in $ks) { [W]::keybd_event([byte]$k[0], [byte]$k[1], [uint32]$k[2], [UIntPtr]::Zero); Ms 60 }
    [array]::Reverse($ks)
    foreach ($k in $ks) { [W]::keybd_event([byte]$k[0], [byte]$k[1], [uint32]$k[2] -bor 2, [UIntPtr]::Zero); Ms 60 }
    Ms 150
  }
  Log "== KS end [ks-$script:mode-$b-$r]"; Ms 400; [W]::Enter(); Ms 1000
  # Last: the Win key opens Start locally; the peer must not see it.
  Log "== KS MetaLeft [ks-$script:mode-$b-$r]"; Ms 250; [W]::Key(0x5B, 0x5B, $true); Ms 1500
  Log "== KS escape-start [ks-$script:mode-$b-$r]"; [W]::Key(0x1B, 0x01, $false); Ms 1000
  Log "== KS refocus [ks-$script:mode-$b-$r] found=$(Focus)"; Ms 500
}
function SasCase($b, $r) {
  $tag = "[ks-$script:mode-$b-$r]"
  Log "== KS sas-q $tag"; Ms 250; [W]::Key(0x51, 0x10, $false); Ms 500
  Log "== KS sas-down $tag fg=$([W]::GetForegroundWindow())"
  [W]::keybd_event(0xA2, 0x1D, 0, [UIntPtr]::Zero); Ms 60; [W]::keybd_event(0xA4, 0x38, 0, [UIntPtr]::Zero); Ms 800
  Log "== KS sas-switch $tag"
  $res = [W]::Sas(); Ms 2000
  Log "== KS sas-x $tag result=$res fg=$([W]::GetForegroundWindow())"; [W]::Key(0x58, 0x2D, $false); Ms 800
  Log "== KS sas-y $tag"; [W]::Key(0x59, 0x15, $false); Ms 800
  Log "== KS sas-end $tag"; Ms 300; [W]::Enter(); Ms 1000
  # Clear whatever the peer still holds before the next case.
  [W]::Key(0xA2, 0x1D, $false); [W]::Key(0xA4, 0x38, $false); [W]::Key(0x1B, 0x01, $false); Ms 500
}
function MapPlan($b, $r) { Ev 'e0' 3 $b $r 0; Ch 'c25' 4 $b $r 25; Ev 'e15' 3 $b $r 15; Ch 'c200' 2 $b $r 200; Sweep $b $r; SasCase $b $r }
Log "== start screen $([Windows.Forms.Screen]::PrimaryScreen.Bounds.Width)x$([Windows.Forms.Screen]::PrimaryScreen.Bounds.Height)"
Session 'base' 'base' 2 'map' 1 { MapPlan 'base' 1 }
Session 'pr' 'pr' 2 'map' 1 { MapPlan 'pr' 1 }
Session 'base' 'base' 2 'map' 2 { MapPlan 'base' 2 }
Session 'pr' 'pr' 2 'map' 2 { MapPlan 'pr' 2 }
Session 'pr' 'is1' 1 'map' 1 { Ch 'c25' 3 'is1' 1 25; Ev 'e0' 2 'is1' 1 0; SasCase 'is1' 1 }
foreach ($m in 'translate', 'legacy') {
  Session 'base' 'base' 2 $m 1 { Ch 'c25' 3 'base' 1 25; Ev 'e15' 2 'base' 1 15 }
  Session 'pr' 'pr' 2 $m 1 { Ch 'c25' 3 'pr' 1 25; Ev 'e15' 2 'pr' 1 15 }
}
Log '== end'

param([Parameter(Mandatory)] [ValidateSet('master', 'vd', 'vd2', 'oldctl')] [string] $Build,
      [ValidateSet('main', 'residue')] [string] $Scenario = 'main')
# PR #17737 virtual-display e2e on one Windows runner with the Amyuni driver: the build under test is
# installed (service + CM) and the same installation is the controller, over direct IP to 127.0.0.1.
#  A. seed: connect, "+" once, close.
#  B. View Only connection with the saved display: the host plugs nothing; the saved entry stays.
#  C. normal connection: the saved display is restored.
#  D. from a clean state (saved entry removed, no virtual display): CM revokes keyboard/mouse, the
#     session reconnects after a server restart, "+" in the reconnected session.
# vd2: #17737 a62bd7216 on both sides. Controls: master fea5ca3fc, vd = the previous head d1655b6ba.
# oldctl: the official 1.5.5 controller (portable) -> a62bd7216 host: B expects the "Peer denied" box
#  for "+" in View Only and the session still open after its Close button; no C or D.
# -Scenario residue: R1 "+" once; R2 the --server is killed with the session open, the controller is closed
#  and the saved entry removed; R3 a new connection sees only the display the killed server left; R4 "Plug out all";
#  R5 "-" once.
# Every CHECK line compares with the value expected for this build; the script exits 1 when one differs
# or the flow stops early, 0 otherwise.
$official = (Resolve-Path official\rustdesk-1.5.5-x86_64.exe -ErrorAction SilentlyContinue)
$hostInstaller = if ($Build -in @('oldhost', 'shot-oldhost')) { $official } else { (Resolve-Path build\rustdesk.exe) }
$ErrorActionPreference = 'Stop'
$out = "$env:RUNNER_TEMP\e2e-out"
New-Item -ItemType Directory -Force $out, "$out\shots", "$out\uia", "$out\logs" | Out-Null

function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }
function Result($k, $v) { $line = "RESULT $Build $k = $v"; Write-Host $line; Add-Content "$out\results.txt" $line }
$script:failed = 0
$script:flowDone = $false
function Check($k, $actual, $expected) {
    if ($expected -is [hashtable]) { $expected = $expected[$Build] }
    $ok = "$actual" -eq "$expected"
    if (-not $ok) { $script:failed++ }
    $line = "CHECK $Build $(if ($ok) { 'pass' } else { 'FAIL' }) $k actual=$actual expected=$expected"
    Write-Host $line; Add-Content "$out\results.txt" $line
}

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class In {
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr e);
    public static void Chord(byte[] vks, byte[] scans) {
        for (int i = 0; i < vks.Length; i++) { keybd_event(vks[i], scans[i], Ext(vks[i]), UIntPtr.Zero); System.Threading.Thread.Sleep(60); }
        for (int i = vks.Length - 1; i >= 0; i--) { keybd_event(vks[i], scans[i], Ext(vks[i]) | 2u, UIntPtr.Zero); System.Threading.Thread.Sleep(60); }
    }
    static uint Ext(byte vk) { return (vk >= 0x21 && vk <= 0x2E) ? 1u : 0u; }
    // A filled dialog button: a blue run 50-200 px wide, still blue 18 px lower, with white 6 px above it.
    // The rightmost one on the first row that has one, as "x,y" in bitmap coordinates (32bpp BGRA).
    public static string BlueButton(byte[] p, int w, int h, int stride) {
        for (int y = 8; y < h - 24; y += 2) {
            int best = -1, start = -1;
            for (int x = 0; x <= w; x++) {
                if (x < w && Blue(p, stride, x, y)) { if (start < 0) start = x; continue; }
                if (start >= 0) {
                    int len = x - start;
                    if (len >= 50 && len <= 200 && White(p, stride, start + len / 2, y - 6) && Blue(p, stride, start + 4, y + 18)) best = start + len / 2;
                    start = -1;
                }
            }
            if (best >= 0) return best + "," + (y + 12);
        }
        return "";
    }
    static bool Blue(byte[] p, int s, int x, int y) { int i = y * s + x * 4; return p[i] > 200 && p[i + 2] < 60 && p[i + 1] > 80 && p[i + 1] < 170; }
    static bool White(byte[] p, int s, int x, int y) { int i = y * s + x * 4; return p[i] > 245 && p[i + 1] > 245 && p[i + 2] > 245; }
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static string Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return r.L + "," + r.T + "," + r.R + "," + r.B; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    // A click delivered to the window's own queue: it does not move the cursor or activate the window, as a
    // click by the person at the controlled machine would not touch the controlling machine's menu.
    public static string PostClick(IntPtr top, int sx, int sy) {
        IntPtr view = FindWindowEx(top, IntPtr.Zero, "FLUTTERVIEW", null);
        if (view == IntPtr.Zero) view = top;
        POINT p; p.X = sx; p.Y = sy; ScreenToClient(view, ref p);
        IntPtr l = (IntPtr)((p.Y << 16) | (p.X & 0xFFFF));
        PostMessage(view, 0x200, IntPtr.Zero, l); System.Threading.Thread.Sleep(80);
        PostMessage(view, 0x201, (IntPtr)1, l); System.Threading.Thread.Sleep(80);
        PostMessage(view, 0x202, IntPtr.Zero, l);
        return "view=" + view + " client=" + p.X + "," + p.Y;
    }
    public static void Move(int x, int y) {
        SetCursorPos(x - 3, y); System.Threading.Thread.Sleep(60);
        SetCursorPos(x, y); mouse_event(1, 1, 0, 0, UIntPtr.Zero); mouse_event(1, -1, 0, 0, UIntPtr.Zero);
    }
    public static void Click(int x, int y) {
        Move(x, y); System.Threading.Thread.Sleep(200);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(80); mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
}
'@
[In]::SetProcessDPIAware() | Out-Null

$script:shotN = 0
function Shot($name) {
    $script:shotN++
    try {
        $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
        $bmp.Save(("$out\shots\{0:D2}-$name.png" -f $script:shotN), [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
    } catch { Write-Host "screenshot $name failed: $_" }
}

$AE = [System.Windows.Automation.AutomationElement]
$TW = [System.Windows.Automation.TreeWalker]::RawViewWalker
function Get-Tree($root, $maxDepth = 40) {
    $acc = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Stack
    $stack.Push(@($root, 0))
    while ($stack.Count -gt 0) {
        $item = $stack.Pop(); $el = $item[0]; $d = $item[1]
        $acc.Add(@($el, $d))
        if ($d -ge $maxDepth) { continue }
        $kids = New-Object System.Collections.Generic.List[object]
        try { $c = $TW.GetFirstChild($el) } catch { $c = $null }
        while ($null -ne $c) { $kids.Add($c); try { $c = $TW.GetNextSibling($c) } catch { $c = $null } }
        for ($i = $kids.Count - 1; $i -ge 0; $i--) { $stack.Push(@($kids[$i], ($d + 1))) }
    }
    return , $acc
}
function Desc($el, $d = 0) {
    try {
        $c = $el.Current; $r = $c.BoundingRectangle
        ('  ' * $d) + ('{0} name="{1}" help="{2}" class="{3}" rect=({4},{5},{6},{7}) enabled={8} pid={9}' -f `
            $c.ControlType.ProgrammaticName, $c.Name, $c.HelpText, $c.ClassName, [int]$r.X, [int]$r.Y, `
            [int]$r.Width, [int]$r.Height, $c.IsEnabled, $c.ProcessId)
    } catch { ('  ' * $d) + "<gone: $_>" }
}
function Dump($root, $file) {
    if ($null -eq $root) { "<no element>" | Set-Content "$out\uia\$file.txt"; return }
    $lines = foreach ($p in (Get-Tree $root)) { Desc $p[0] $p[1] }
    $lines | Set-Content "$out\uia\$file.txt"
}
function Top-Windows { $AE::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) }
function Dump-Top($file) { (Top-Windows | ForEach-Object { Desc $_ }) | Set-Content "$out\uia\$file.txt" }
function Find-El($root, [scriptblock] $pred, $timeoutSec = 10) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        if ($null -ne $root) {
            foreach ($p in (Get-Tree $root)) {
                try { if (& $pred $p[0].Current) { return $p[0] } } catch {}
            }
        }
        Start-Sleep -Milliseconds 700
    } while ((Get-Date) -lt $deadline)
    return $null
}
function Center($el) { $r = $el.Current.BoundingRectangle; return @([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) }
function Click-El($el) { $xy = Center $el; [In]::Click($xy[0], $xy[1]) }
function Hover-El($el) { $xy = Center $el; [In]::Move($xy[0], $xy[1]) }
function Invoke-El($el) {
    try {
        $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        return 'uia-invoke'
    } catch {
        Click-El $el
        return 'mouse-click'
    }
}
function Rd-Procs {
    Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | ForEach-Object {
        "pid=$($_.ProcessId) ppid=$($_.ParentProcessId) session=$($_.SessionId) cmd=$($_.CommandLine)"
    }
}
function Cm-Pids { @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | Where-Object { $_.CommandLine -match '--cm' } | ForEach-Object { [int]$_.ProcessId }) }
function Find-Top([scriptblock] $pred, $timeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        foreach ($w in (Top-Windows)) { try { if (& $pred $w) { return $w } } catch {} }
        Start-Sleep 1
    } while ((Get-Date) -lt $deadline)
    return $null
}
$peerDir = "$env:APPDATA\RustDesk\config\peers"
function Vd-Option {
    $f = Get-ChildItem -LiteralPath $peerDir -Filter '127.0.0.1*.toml' -Force -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $f) { return '<no peer file>' }
    $m = Select-String -LiteralPath $f.FullName -Pattern "^\s*virtual-display\s*=\s*['""]([^'""]*)['""]"
    if ($null -eq $m) { return '<unset>' }
    return "'" + $m.Matches[0].Groups[1].Value + "'"
}


Step "configure ($Build) before install"
Write-Output "session: $((Get-Process -Id $PID).SessionId) user: $(whoami)"
# Diagnostic only: query.exe exits 1 without an interactive session; the script's own exit code decides.
try { query user 2>&1 | Out-String | Write-Output } catch { Write-Output "query user: $_" }
$pw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Write-Output "::add-mask::$pw"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$opts = @"
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
verification-method = 'use-permanent-password'
approve-mode = 'password'
"@
$sysRoot = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk'
$sc = '{"enabled":true,"pass_through":false,"bindings":[{"action":"toggle_view_only","mods":["primary","alt","shift"],"key":"v"},{"action":"screenshot","mods":["primary","alt","shift"],"key":"p"},{"action":"switch_display_next","mods":["primary","alt","shift"],"key":"arrow_right"}]}'
New-Item -ItemType Directory -Force "$env:APPDATA\RustDesk\config" | Out-Null
[IO.File]::WriteAllText("$env:APPDATA\RustDesk\config\RustDesk_local.toml", "[options]`nkeyboard-shortcuts = '$sc'`n", $utf8)
foreach ($cfg in "$sysRoot\config", "$env:APPDATA\RustDesk\config") {
    New-Item -ItemType Directory -Force $cfg | Out-Null
    [IO.File]::WriteAllText("$cfg\RustDesk.toml", "password = '$pw'`n", $utf8)
    [IO.File]::WriteAllText("$cfg\RustDesk2.toml", $opts, $utf8)
}


Step "install"
$p = Start-Process -FilePath $hostInstaller -ArgumentList '--silent-install' -PassThru
if (-not $p.WaitForExit(240000)) { Write-Output 'silent install still running after 240 s' }
$deadline = (Get-Date).AddSeconds(180)
while (-not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) {
    if ((Get-Date) -gt $deadline) { Write-Output 'no listener on 21118'; break }
    Start-Sleep 2
}
Get-Service RustDesk -ErrorAction SilentlyContinue | Format-List Name, Status | Out-String | Write-Output
Rd-Procs
Start-Sleep 5
Shot 'installed'

Copy-Item drv\usbmmidd_v2 "$env:ProgramFiles\RustDesk\usbmmidd_v2" -Recurse -Force
Result 'driver_files' ((Get-ChildItem "$env:ProgramFiles\RustDesk\usbmmidd_v2" | ForEach-Object { $_.Name }) -join ' ')
Result 'monitors_installed' ([In]::GetSystemMetrics(80))

# Positions on the 1024x768 runner screen. The step-8 exploration (one display, keyboard icon shown) found
# "Display Settings" at x=476 and the toolbar's red close button at x~612. A second display adds monitor
# icons and re-centres the toolbar, so positions are taken relative to the red close button, calibrated
# at the first connection, which has the step-8 layout.
$IconY = 66
$VdDy = 330                    # "Virtual display" row of the Display Settings menu
$RowY = 322                    # the "- N +" row of the Amyuni submenu
$CmKeyboard = @(61, 355)       # CM keyboard/mouse permission button once the CM sits at (0, 150)
$script:redOffset = $null      # red close centre minus Display Settings x
function Grab($x0, $y0, $w, $h) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x0, $y0, 0, 0, $bmp.Size)
    $g.Dispose()
    return $bmp
}
# The widest red run on the toolbar row is its close button (~28 px); the mirrored tab row below
# the title bar also shows a small red shield icon in the same rows.
function Red-Center {
    $bmp = Grab 0 55 1024 22
    $xs = @()
    for ($x = 0; $x -lt $bmp.Width; $x++) {
        for ($y = 0; $y -lt $bmp.Height; $y++) {
            $c = $bmp.GetPixel($x, $y)
            if ($c.R -gt 200 -and $c.G -lt 140 -and $c.B -lt 140) { $xs += $x; break }
        }
    }
    $bmp.Dispose()
    $best = $null; $start = $null; $prev = $null
    foreach ($x in ($xs + @(100000))) {
        if ($null -ne $start -and $x -gt $prev + 3) {
            if ($null -eq $best -or ($prev - $start) -gt ($best[1] - $best[0])) { $best = @($start, $prev) }
            $start = $null
        }
        if ($null -eq $start) { $start = $x }
        $prev = $x
    }
    if ($null -eq $best -or ($best[1] - $best[0]) -lt 16) { return $null }
    return [int](($best[0] + $best[1]) / 2)
}
function Dark-Columns($x0, $x1, $y0, $y1) {
    $bmp = Grab $x0 $y0 ($x1 - $x0) ($y1 - $y0)
    $cols = @()
    for ($x = 0; $x -lt $bmp.Width; $x++) {
        for ($y = 0; $y -lt $bmp.Height; $y++) {
            $c = $bmp.GetPixel($x, $y)
            if (($c.R + $c.G + $c.B) -lt 600) { $cols += ($x0 + $x); break }
        }
    }
    $bmp.Dispose()
    return , $cols
}
function Clusters($cols) {
    $out = @(); $start = $null; $prev = $null
    foreach ($x in $cols) {
        if ($null -eq $start) { $start = $x }
        elseif ($x -gt $prev + 3) { $out += , @($start, $prev); $start = $x }
        $prev = $x
    }
    if ($null -ne $start) { $out += , @($start, $prev) }
    return , @($out | Where-Object { $_[1] - $_[0] -ge 3 })
}
function Blue-Button {
    $bmp = Grab 300 200 700 450
    $d = $bmp.LockBits((New-Object System.Drawing.Rectangle 0, 0, $bmp.Width, $bmp.Height), [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bytes = New-Object byte[] ($d.Stride * $d.Height)
    [System.Runtime.InteropServices.Marshal]::Copy($d.Scan0, $bytes, 0, $bytes.Length)
    $r = [In]::BlueButton($bytes, $d.Width, $d.Height, $d.Stride)
    $bmp.UnlockBits($d); $bmp.Dispose()
    if ($r -eq '') { return $null }
    $xy = $r.Split(',')
    return @((300 + [int]$xy[0]), (200 + [int]$xy[1]))
}
function Click-Dialog($label) {
    $b = Blue-Button
    Result "dialog_button_$label" $(if ($null -eq $b) { 'none' } else { "$($b[0]),$($b[1])" })
    if ($null -ne $b) { [In]::Click($b[0], $b[1]); Start-Sleep 2 }
    return ($null -ne $b)
}
# An unpinned toolbar collapses 5 s after the pointer enters the canvas; the chevron on its handle
# expands it. Park the pointer on the CM afterwards so it stays expanded.
function Ensure-Toolbar($label) {
    for ($i = 1; $i -le 3; $i++) {
        $r = Red-Center
        if ($null -ne $r) { return $r }
        [In]::Click(531, 43)
        [In]::Move(150, 500)
        Start-Sleep 2
        Shot "expand-$label-$i"
    }
    return (Red-Center)
}
function Display-X($label) {
    $r = Ensure-Toolbar $label
    if ($null -eq $r) { Result "toolbar_$label" 'no red close button'; return $null }
    if ($null -eq $script:redOffset) { $script:redOffset = $r - 476; Result 'red_offset' $script:redOffset }
    $icons = (Clusters (Dark-Columns 200 900 ($IconY - 9) ($IconY + 9)) | ForEach-Object { "$($_[0])-$($_[1])" }) -join ' '
    Write-Output "toolbar ($label): red=$r icons: $icons" | Out-Host
    return $r - $script:redOffset
}
# The submenu row reads "-  N  +": three glyph clusters right of the parent menu.
function Find-Plus($dx, $label) {
    $cl = Clusters (Dark-Columns ($dx + 192) ($dx + 424) ($RowY - 8) ($RowY + 8))
    $desc = ($cl | ForEach-Object { "$($_[0])-$($_[1])" }) -join ' '
    Write-Output "glyph clusters on the submenu row ($label): $desc" | Out-Host
    if ($cl.Count -ge 3) { return [int](($cl[2][0] + $cl[2][1]) / 2) }
    return $null
}
function Plus-Once($label) {
    $dx = Display-X $label
    if ($null -eq $dx) { return }
    [In]::Click($dx, $IconY); Start-Sleep 2
    [In]::Move($dx + 34, $VdDy); Start-Sleep 2
    Shot "submenu-$label"
    $x = Find-Plus $dx $label
    Result "plus_found_$label" ($null -ne $x)
    $script:afterPlusBox = $null
    if ($null -ne $x) { [In]::Click($x, $RowY); Start-Sleep 8; Shot "after-plus-$label"; $script:afterPlusBox = Dialog-Button "after_plus_$label" }
    # Escape does not close the menu; its toolbar button does. Re-read the position: the toolbar may have moved.
    $dx2 = Display-X "$label-close"
    if ($null -ne $dx2) { [In]::Click($dx2, $IconY); Start-Sleep 2 }
}

# Display Settings counted from the close button: Display Settings, Keyboard (only with keyboard permission), Chat, REC, close.
function Menu-Shot($label, $fromRed) {
    $r = Ensure-Toolbar $label
    if ($null -eq $r) { Result "menu_$label" 'no red close button'; return }
    $dx = $r - $fromRed
    [In]::Click($dx, $IconY); Start-Sleep 2
    [In]::Move($dx + 34, $VdDy); Start-Sleep 2
    Shot "menu-$label"
    $script:menuPlus = ($null -ne (Find-Plus $dx $label))
    Result "menu_plus_$label" $script:menuPlus
    [In]::Click($dx, $IconY); Start-Sleep 2
}
function Monitors { [In]::GetSystemMetrics(80) }
function Peer-File { Get-ChildItem -LiteralPath $peerDir -Filter '127.0.0.1*.toml' -Force -ErrorAction SilentlyContinue | Select-Object -First 1 }
function ViewOnly-Flag {
    $f = Peer-File
    if ($null -eq $f) { return '<no peer file>' }
    $m = Select-String -LiteralPath $f.FullName -Pattern '^\s*view_only\s*=\s*(\S+)'
    if ($null -eq $m) { return '<unset>' }
    return $m.Matches[0].Groups[1].Value
}
function Set-ViewOnly([bool] $on) {
    $f = Peer-File
    $v = if ($on) { 'true' } else { 'false' }
    $lines = @(Get-Content -LiteralPath $f.FullName)
    if (@($lines | Where-Object { $_ -match '^\s*view_only\s*=' }).Count -gt 0) {
        $lines = @($lines | ForEach-Object { if ($_ -match '^\s*view_only\s*=') { "view_only = $v" } else { $_ } })
    } else {
        $lines = @("view_only = $v") + $lines
    }
    [IO.File]::WriteAllText($f.FullName, (($lines -join "`n") + "`n"), $utf8)
}
function State($label) {
    Result "monitors_$label" (Monitors)
    Result "vd_option_$label" (Vd-Option)
    Result "view_only_$label" (ViewOnly-Flag)
}
function Ctl-Procs { @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | Where-Object { $_.CommandLine -match '--connect' }) }
function Server-Procs { @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" | Where-Object { $_.CommandLine -match '--server' }) }
function Established { @(Get-NetTCPConnection -LocalPort 21118 -State Established -ErrorAction SilentlyContinue).Count }
$exe = switch ($Build) {
    { $_ -in @('oldctl', 'shot-oldctl') } { $official }
    { $_ -in @('oldhost', 'shot-oldhost') } { (Resolve-Path build\rustdesk.exe) }
    default { "$env:ProgramFiles\RustDesk\rustdesk.exe" }
}
Result 'host_installer' (Split-Path -Leaf $hostInstaller)
Result 'controller' $exe
$script:cmH = [IntPtr]::Zero
$script:ctlRect = $null
function Place-Cm {
    $cm = Find-Top { param($w) (Cm-Pids) -contains $w.Current.ProcessId } 60
    if ($null -eq $cm) { Write-Output 'no CM window'; return }
    $script:cmH = [IntPtr]$cm.Current.NativeWindowHandle
    [In]::ShowWindow($script:cmH, 4) | Out-Null
    [In]::SetWindowPos($script:cmH, [IntPtr](-1), 0, 150, 0, 0, 0x11) | Out-Null
}
function Connect($label) {
    Start-Process -FilePath $exe -ArgumentList '--connect', '127.0.0.1', '--password', $pw
    $ctl = Find-Top { param($w) $w.Current.Name -like '*127.0.0.1*' -and (Cm-Pids) -notcontains $w.Current.ProcessId } 60
    Start-Sleep 5
    # Later sessions reopen at the size and place the peer saved; the toolbar positions are calibrated on A's.
    if ($null -ne $ctl) {
        $h = [IntPtr]$ctl.Current.NativeWindowHandle
        if ($null -eq $script:ctlRect) { $script:ctlRect = [In]::Rect($h) }
        else {
            $r = @($script:ctlRect.Split(',') | ForEach-Object { [int]$_ })
            [In]::SetWindowPos($h, [IntPtr]::Zero, $r[0], $r[1], $r[2] - $r[0], $r[3] - $r[1], 0x4) | Out-Null
            Start-Sleep 2
        }
        Result "ctl_rect_$label" ([In]::Rect($h))
    }
    Place-Cm
    Start-Sleep 20
    Write-Output "connected ($label): ctl=$($null -ne $ctl) established=$(Established)"
    Shot "connected-$label"
}
function Ctl-Window { Find-Top { param($w) $w.Current.Name -like '*127.0.0.1*' -and (Cm-Pids) -notcontains $w.Current.ProcessId } 5 }
function Clear-VdOption {
    $f = Peer-File
    if ($null -eq $f) { return }
    $lines = @(Get-Content -LiteralPath $f.FullName | Where-Object { $_ -notmatch '^\s*virtual-display\s*=' })
    [IO.File]::WriteAllText($f.FullName, (($lines -join "`n") + "`n"), $utf8)
}
function Dialog-Button($label) {
    $b = Blue-Button
    Result "dialog_$label" $(if ($null -eq $b) { 'none' } else { "$($b[0]),$($b[1])" })
    return $b
}
# Opens Display Settings > Virtual display and clicks "-" ('minus') or "Plug out all" ('all') on the Amyuni submenu.
function Submenu-Click($label, $what) {
    $dx = Display-X $label
    if ($null -eq $dx) { Result "submenu_$label" 'no toolbar'; return $false }
    [In]::Click($dx, $IconY); Start-Sleep 2
    [In]::Move($dx + 34, $VdDy); Start-Sleep 2
    Shot "submenu-$label"
    $cl = Clusters (Dark-Columns ($dx + 192) ($dx + 424) ($RowY - 8) ($RowY + 8))
    Result "submenu_clusters_$label" (($cl | ForEach-Object { "$($_[0])-$($_[1])" }) -join ' ')
    # With two displays the wider parent menu puts its submenu arrow in the band: take the "- N +" triple,
    # a narrow digit between two glyphs about 10-18 px wide.
    $t = $null
    for ($i = 0; $i + 2 -lt $cl.Count; $i++) {
        $a = $cl[$i]; $b = $cl[$i + 1]; $c = $cl[$i + 2]
        $wa = $a[1] - $a[0]; $wb = $b[1] - $b[0]; $wc = $c[1] - $c[0]
        if ($wa -ge 9 -and $wa -le 18 -and $wb -le 8 -and $wc -ge 9 -and $wc -le 18 -and ($b[0] - $a[1]) -ge 12 -and ($b[0] - $a[1]) -le 40 -and ($c[0] - $b[1]) -ge 12 -and ($c[0] - $b[1]) -le 40) { $t = @($a, $b, $c); break }
    }
    Result "submenu_triple_$label" $(if ($null -eq $t) { 'none' } else { ($t | ForEach-Object { "$($_[0])-$($_[1])" }) -join ' ' })
    if ($null -eq $t) { return $false }
    if ($what -eq 'minus') { $x = [int](($t[0][0] + $t[0][1]) / 2); $y = $RowY }
    else { $x = [int](($t[0][0] + $t[2][1]) / 2); $y = $RowY + 35 }
    Result "click_$label" "$x,$y"
    [In]::Click($x, $y); Start-Sleep 8
    Shot "after-$what-$label"
    $script:afterBox = Dialog-Button "after_$($what)_$label"
    # A menu item closes the menu; the "-" button leaves it open.
    $still = Clusters (Dark-Columns ($dx + 192) ($dx + 424) ($RowY - 8) ($RowY + 8))
    if ($still.Count -ge 3) {
        $dx2 = Display-X "$label-close"
        if ($null -ne $dx2) { [In]::Click($dx2, $IconY); Start-Sleep 2 }
    }
    return $true
}
function Close-Session($label) {
    Rd-Procs | Set-Content "$out\procs-$label.txt"
    $pids = @(Ctl-Procs | ForEach-Object { [int]$_.ProcessId })
    $w = Find-Top { param($w) $w.Current.Name -like '*127.0.0.1*' -and (Cm-Pids) -notcontains $w.Current.ProcessId } 5
    if ($null -ne $w) { $pids += [int]$w.Current.ProcessId }
    Result "closed_pids_$label" (@($pids | Sort-Object -Unique).Count)
    $pids | Sort-Object -Unique | ForEach-Object { Stop-Process -Id $_ -Force -ErrorAction SilentlyContinue }
    Start-Sleep 12
    Result "monitors_after_close_$label" (Monitors)
    Shot "closed-$label"
}

try {
  if ($Scenario -eq 'residue') {
    Step "R1. connect, + once"
    State 'start'
    Connect 'R1'
    Plus-Once 'R1'
    State 'R1_after_plus'
    Check 'R1_monitors_after_plus' (Monitors) 2
    Step "R2. kill the --server with the session open; close the controller; remove the saved entry"
    Server-Procs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(15)
    while ((Established) -gt 0 -and (Get-Date) -lt $deadline) { Start-Sleep 1 }
    Result 'established_after_kill' (Established)
    Close-Session 'R2'
    Check 'R2_display_left_by_killed_server' (Monitors) 2
    Clear-VdOption
    Result 'R2_saved_cleared' (Vd-Option)
    $deadline = (Get-Date).AddSeconds(90)
    while (((@(Server-Procs).Count -eq 0) -or -not (Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue)) -and (Get-Date) -lt $deadline) { Start-Sleep 2 }
    Result 'R2_server_procs' (@(Server-Procs).Count)
    Start-Sleep 5
    Step "R3. new connection: only the display the killed server left"
    Connect 'R3'
    State 'R3_connected'
    Check 'R3_monitors' (Monitors) 2
    Step "R4. Plug out all"
    Check 'R4_menu_found' (Submenu-Click 'R4' 'all') $true
    State 'R4_after_plug_out_all'
    # From the source: the restarted server's own count is 0, so "Plug out all" unplugs nothing.
    Check 'R4_monitors_after_plug_out_all' (Monitors) 2
    Step "R5. - once"
    Check 'R5_menu_found' (Submenu-Click 'R5' 'minus') $true
    State 'R5_after_minus'
    Check 'R5_monitors_after_minus' (Monitors) 1
    Check 'R5_no_box' ($null -eq $script:afterBox) $true
    Close-Session 'R5'
    Check 'R5_monitors_after_close' (Monitors) 1
  } else {
    Step "A. seed: connect, + once, close"
    State 'start'
    Connect 'A'
    State 'A_connected'
    Plus-Once 'A'
    State 'A_after_plus'
    Check 'A_monitors_after_plus' (Monitors) 2
    Check 'A_saved_after_plus' (Vd-Option) "',0'"
    Check 'A_no_box_after_plus' ($null -eq $script:afterPlusBox) $true
    Close-Session 'A'
    Check 'A_monitors_after_close' (Monitors) 1

    Step "B. View Only connection with the saved display"
    Set-ViewOnly $true
    Result 'view_only_set' (ViewOnly-Flag)
    Connect 'B'
    State 'B_connected'
    $box = Dialog-Button 'B_connected'
    Check 'B_monitors_view_only' (Monitors) @{ vd2 = 1; vd = 1; master = 2; oldctl = 1 }
    Check 'B_saved_view_only' (Vd-Option) @{ vd2 = "',0'"; vd = "''"; master = "',0'"; oldctl = "',0'" }
    if ($Build -eq 'oldctl') {
        # 1.5.5 restores the saved display at connect and offers the menu in View Only. The box for the
        # restore races 1.5.5's first-image handler, which dismisses every dialog: recorded, not checked.
        if ($null -ne $box) { [In]::Click($box[0], $box[1]); Start-Sleep 3 }
        Plus-Once 'B_view_only'
        $box2 = $script:afterPlusBox
        Check 'B_refusal_box_after_plus' ($null -ne $box2) $true
        State 'B_after_plus_view_only'
        Check 'B_monitors_after_plus' (Monitors) 1
        # Known limit: the released controller saves the refused entry.
        Check 'B_saved_after_plus' (Vd-Option) "',0,0'"
        if ($null -ne $box2) { [In]::Click($box2[0], $box2[1]); Start-Sleep 3 }
        Shot 'B-after-close-button'
        Check 'B_session_open_after_close_button' (((Established) -gt 0) -and ($null -ne (Ctl-Window))) $true
        Close-Session 'B'
    } else {
        Check 'B_no_box' ($null -eq $box) $true
        Menu-Shot 'B-view-only' 144
        Check 'B_menu_offers_plus' $script:menuPlus @{ vd2 = $false; vd = $false; master = $true }
        Close-Session 'B'
        Check 'B_monitors_after_close' (Monitors) 1

        Step "C. normal connection restores the saved display"
        Set-ViewOnly $false
        Connect 'C'
        Start-Sleep 10
        State 'C_connected'
        Check 'C_monitors_restored' (Monitors) @{ vd2 = 2; vd = 1; master = 2 }
        Check 'C_saved' (Vd-Option) @{ vd2 = "',0'"; vd = "''"; master = "',0'" }
        Close-Session 'C'
        Check 'C_monitors_after_close' (Monitors) 1

        Step "D. clean state; CM revokes keyboard/mouse, the session reconnects, +"
        # Without this, a restore at the reconnect adds to the display the killed server left plugged in.
        Clear-VdOption
        Result 'D_saved_cleared' (Vd-Option)
        Connect 'D'
        State 'D_connected'
        Check 'D_monitors_clean' (Monitors) 1
        Result 'revoke' ([In]::PostClick($script:cmH, $CmKeyboard[0], $CmKeyboard[1]))
        Start-Sleep 4
        Shot 'D-after-revoke'
        Menu-Shot 'D-revoked' 108
        Server-Procs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        $deadline = (Get-Date).AddSeconds(15)
        while ((Established) -gt 0 -and (Get-Date) -lt $deadline) { Start-Sleep 1 }
        Result 'established_after_kill' (Established)
        # The controller shows "Connection error" without auto-retry; its Retry reconnects the same session.
        for ($i = 1; $i -le 5 -and (Established) -eq 0; $i++) {
            Start-Sleep 10
            Result "server_procs_$i" (@(Server-Procs).Count)
            Shot "D-dialog-$i"
            if (Click-Dialog "D-retry-$i") {
                $deadline = (Get-Date).AddSeconds(30)
                while ((Established) -eq 0 -and (Get-Date) -lt $deadline) { Start-Sleep 2 }
            }
        }
        Check 'D_reconnected' ((Established) -gt 0) $true
        Start-Sleep 20
        Place-Cm
        Shot 'D-reconnected'
        State 'D_reconnected'
        Check 'D_monitors_reconnected' (Monitors) 1
        Plus-Once 'D'
        State 'D_after_plus'
        Check 'D_monitors_after_plus' (Monitors) 2
        Check 'D_saved_after_plus' (Vd-Option) "',0'"
        Check 'D_no_box_after_plus' ($null -eq $script:afterPlusBox) $true
    }
  }
    $script:flowDone = $true
} catch {
    Write-Output "UI flow stopped: $_"
    Write-Output $_.ScriptStackTrace
    Shot 'error'
}

Step "collect"
foreach ($pair in @(@("$sysRoot\log", 'service-log'), @("$env:APPDATA\RustDesk\log", 'user-log'), @($peerDir, 'peers'))) {
    if (Test-Path -LiteralPath $pair[0]) { Copy-Item -LiteralPath $pair[0] -Destination "$out\logs\$($pair[1])" -Recurse -Force }
}
$grep = Get-ChildItem -LiteralPath "$out\logs" -Recurse -File -Force | ForEach-Object {
    Select-String -LiteralPath $_.FullName -Pattern 'virtual display|toggle_virtual|ToggleVirtualDisplay|plug|permission|view.only|shortcut' -ErrorAction SilentlyContinue |
        Select-Object -First 60 | ForEach-Object { "$($_.Filename):$($_.LineNumber): $($_.Line)" }
}
$grep | Set-Content "$out\log-grep.txt"
Step "results"
Get-Content "$out\results.txt"
if (-not $script:flowDone) { Write-Output "FAIL: the UI flow stopped early"; exit 1 }
if ($script:failed -gt 0) { Write-Output "FAIL: $($script:failed) check(s) differ"; exit 1 }
Write-Output "PASS: all checks"
exit 0

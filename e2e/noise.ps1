# A maximized, topmost window that repaints random noise every 50 ms, so video keeps flowing.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$f = New-Object Windows.Forms.Form
$f.WindowState = 'Maximized'; $f.FormBorderStyle = 'None'; $f.TopMost = $true; $f.Text = 'e2e noise'
$pb = New-Object Windows.Forms.PictureBox
$pb.Dock = 'Fill'; $pb.SizeMode = 'StretchImage'
$f.Controls.Add($pb)
$w = 320; $h = 240
$bmp = New-Object Drawing.Bitmap $w, $h, ([Drawing.Imaging.PixelFormat]::Format32bppRgb)
$buf = New-Object byte[] ($w * $h * 4)
$rnd = New-Object Random
$t = New-Object Windows.Forms.Timer
$t.Interval = 50
$t.Add_Tick({
  $rnd.NextBytes($buf)
  $d = $bmp.LockBits((New-Object Drawing.Rectangle 0, 0, $w, $h), 'WriteOnly', $bmp.PixelFormat)
  [Runtime.InteropServices.Marshal]::Copy($buf, 0, $d.Scan0, $buf.Length)
  $bmp.UnlockBits($d)
  $pb.Image = $bmp
  $pb.Refresh()
})
$t.Start()
[Windows.Forms.Application]::Run($f)

param([string] $Out)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$img = [System.Windows.Forms.Clipboard]::GetImage()
if (-not $img) { "winforms: NULL ContainsImage=$([System.Windows.Forms.Clipboard]::ContainsImage())"; exit }
$b = New-Object System.Drawing.Bitmap $img
$r = New-Object System.Drawing.Rectangle 0, 0, $b.Width, $b.Height
$d = $b.LockBits($r, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$n = $b.Width * 4
$bytes = New-Object byte[] ($n * $b.Height)
for ($y = 0; $y -lt $b.Height; $y++) {
  [System.Runtime.InteropServices.Marshal]::Copy([IntPtr]($d.Scan0.ToInt64() + $y * $d.Stride), $bytes, $y * $n, $n)
}
$b.UnlockBits($d)
$fs = [System.IO.File]::Create($Out)
$hdr = [System.Text.Encoding]::ASCII.GetBytes('BGRA') + [BitConverter]::GetBytes([uint32]$b.Width) + [BitConverter]::GetBytes([uint32]$b.Height)
$fs.Write($hdr, 0, $hdr.Length); $fs.Write($bytes, 0, $bytes.Length); $fs.Close()
"winforms: $($b.Width)x$($b.Height) source $($img.PixelFormat)"

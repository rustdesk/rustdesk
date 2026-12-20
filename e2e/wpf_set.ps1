# Puts an 8-bit indexed image on the clipboard the way a WPF app copies one.
# The data file holds a 256-entry RGB palette (768 bytes), then W*H palette indices, top row first.
param([string] $Data, [int] $W, [int] $H)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, WindowsBase
$bytes = [IO.File]::ReadAllBytes($Data)
$colors = New-Object 'System.Collections.Generic.List[System.Windows.Media.Color]'
for ($i = 0; $i -lt 256; $i++) {
    $colors.Add([System.Windows.Media.Color]::FromRgb($bytes[3 * $i], $bytes[3 * $i + 1], $bytes[3 * $i + 2]))
}
$palette = [System.Windows.Media.Imaging.BitmapPalette]::new($colors)
$pixels = New-Object byte[] ($W * $H)
[Array]::Copy($bytes, 768, $pixels, 0, $W * $H)
$bmp = [System.Windows.Media.Imaging.BitmapSource]::Create($W, $H, 96, 96, [System.Windows.Media.PixelFormats]::Indexed8, $palette, $pixels, $W)
[System.Windows.Clipboard]::SetImage($bmp)
'wpf: SetImage done'

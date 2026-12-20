# Copies to the clipboard the way .NET WinForms apps do: Clipboard.SetImage / SetText
# (SetDataObject with copy=true: OleSetClipboard, then OleFlushClipboard).
param([string] $Kind = 'image', [int] $W = 64, [int] $H = 32, [int] $Seed = 1)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if ($Kind -eq 'image') {
    $bmp = New-Object System.Drawing.Bitmap($W, $H, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    for ($i = 0; $i -lt 16; $i++) {
        $c = [System.Drawing.Color]::FromArgb(255, ($i * 37 + $Seed * 7) % 256, ($i * 59 + $Seed * 13) % 256, ($i * 17 + $Seed * 29) % 256)
        $b = New-Object System.Drawing.SolidBrush($c)
        $g.FillRectangle($b, [int]($W * ($i % 4) / 4), [int]($H * [math]::Floor($i / 4) / 4), [int][math]::Ceiling($W / 4), [int][math]::Ceiling($H / 4))
        $b.Dispose()
    }
    $g.Dispose()
}
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    if ($Kind -eq 'text') { [System.Windows.Forms.Clipboard]::SetText("winforms text $Seed") }
    elseif ($Kind -eq 'settext') { Set-Clipboard -Value "Set-Clipboard text $Seed" }
    elseif ($Kind -eq 'filestext') {
        $f = Join-Path $env:TEMP "clip-e2e-file-$Seed.txt"
        Set-Content -Path $f -Value "file $Seed"
        $o = New-Object System.Windows.Forms.DataObject
        $list = New-Object System.Collections.Specialized.StringCollection
        [void]$list.Add($f)
        $o.SetFileDropList($list)
        $o.SetText("files and text $Seed")
        [System.Windows.Forms.Clipboard]::SetDataObject($o, $true)
    }
    else { [System.Windows.Forms.Clipboard]::SetImage($bmp) }
    "ok ms=$($sw.ElapsedMilliseconds)"
} catch {
    "error ms=$($sw.ElapsedMilliseconds): $($_.Exception.Message)"
}

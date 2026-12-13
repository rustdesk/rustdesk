param([Parameter(Mandatory)] [ValidateSet('copy', 'setfiles', 'paste', 'formats')] [string] $Op, [string[]] $Paths = @(), [int] $Keep = 0)
# Clipboard steps as a user does them in Explorer. Run with -STA. -Keep keeps the process, and the
# shell objects it made, alive for that many seconds.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
# -File passes a list as one comma-joined string.
$Paths = @($Paths | ForEach-Object { $_ -split ',' })
switch ($Op) {
    # Explorer's own "Copy" on one file: puts the shell's data object on the clipboard.
    'copy' {
        $sh = New-Object -ComObject Shell.Application
        $item = $sh.NameSpace((Split-Path -Parent $Paths[0])).ParseName((Split-Path -Leaf $Paths[0]))
        if (-not $item) { throw "not found: $($Paths[0])" }
        $item.InvokeVerb('copy')
    }
    # Several files at once, as a file drop list.
    'setfiles' { Set-Clipboard -LiteralPath $Paths }
    # Explorer's "Paste" on a folder: the shell's copy engine reads the clipboard's data object.
    'paste' {
        $sh = New-Object -ComObject Shell.Application
        $sh.NameSpace($Paths[0]).Self.InvokeVerb('paste')
    }
    'formats' {
        $o = [Windows.Forms.Clipboard]::GetDataObject()
        if ($o) { $o.GetFormats($false) -join ',' } else { 'none' }
    }
}
if ($Keep) { Start-Sleep $Keep }

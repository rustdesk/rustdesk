param([Parameter(Mandatory)] [ValidateSet('copy', 'setfiles', 'paste', 'formats', 'settext', 'gettext')] [string] $Op, [string[]] $Paths = @(), [int] $Keep = 0)
# Clipboard steps as a user does them in Explorer. Run with -STA. -Keep keeps the process, and the
# shell objects it made, alive for that many seconds, pumping messages so that other processes can
# call into them.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
# -File passes a list as one comma-joined string.
$Paths = @($Paths | ForEach-Object { $_ -split ',' })
function Pump($sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 }
}
function SetFiles($list) {
    $d = New-Object Windows.Forms.DataObject
    $sc = New-Object Collections.Specialized.StringCollection
    $sc.AddRange([string[]]$list)
    $d.SetFileDropList($sc)
    $d.SetData('Preferred DropEffect', (New-Object IO.MemoryStream(, [byte[]](5, 0, 0, 0))))
    # copy=true flushes the clipboard, so the list outlives this process.
    [Windows.Forms.Clipboard]::SetDataObject($d, $true)
}
switch ($Op) {
    # Explorer's own "Copy" on one file: puts the shell's data object on the clipboard.
    'copy' {
        $sh = New-Object -ComObject Shell.Application
        $item = $sh.NameSpace((Split-Path -Parent $Paths[0])).ParseName((Split-Path -Leaf $Paths[0]))
        if (-not $item) { throw "not found: $($Paths[0])" }
        $item.InvokeVerb('copy')
        Pump 2
        if (-not [Windows.Forms.Clipboard]::ContainsFileDropList()) {
            Write-Output 'shell copy left no file list; setting one'
            SetFiles $Paths
        }
    }
    # Several files at once, as a file drop list.
    'setfiles' { SetFiles $Paths }
    # Explorer's "Paste" on a folder: the shell's copy engine reads the clipboard's data object.
    'paste' {
        $sh = New-Object -ComObject Shell.Application
        $sh.NameSpace($Paths[0]).Self.InvokeVerb('paste')
    }
    'settext' { [Windows.Forms.Clipboard]::SetText($Paths[0]) }
    'gettext' { if ([Windows.Forms.Clipboard]::ContainsText()) { 'text=' + [Windows.Forms.Clipboard]::GetText() } else { 'no text' } }
    'formats' {
        $o = [Windows.Forms.Clipboard]::GetDataObject()
        if ($o) { $o.GetFormats($false) -join ',' } else { 'none' }
    }
}
if ($Keep) { Pump $Keep }

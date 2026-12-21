# W3: does create_shortcut leave its uniquely named VBS behind when cscript cannot start?
param([string] $Exe)
$ErrorActionPreference = 'Continue'
$id = '123456789'
$desk = [Environment]::GetFolderPath('Desktop')
$lnk = Join-Path $desk "$id.lnk"
$atTemp = "$env:SystemDrive\r17407@tmp"
New-Item -ItemType Directory -Force $atTemp | Out-Null
$dirs = @($env:TEMP, $env:TMP, $atTemp, "$env:SystemDrive\ProgramData", "$env:SystemDrive\Windows\Temp") | Select-Object -Unique
function Get-Vbs {
    foreach ($d in $dirs) { Get-ChildItem -LiteralPath $d -Filter 'RustDesk_connect_shortcut_*.vbs' -Force -ErrorAction SilentlyContinue }
}
function Probe-Cscript {
    try {
        $p = Start-Process cscript.exe -ArgumentList '//nologo', '//?' -PassThru -Wait -WindowStyle Hidden -ErrorAction Stop
        "starts (exit $($p.ExitCode))"
    } catch { "does not start: $($_.Exception.Message)" }
}
function Run-Case([string] $Name, [int] $Times, [scriptblock] $Setup, [scriptblock] $Teardown, [string] $Temp) {
    & $Setup
    $before = @(Get-Vbs).FullName
    Remove-Item -LiteralPath $lnk -ErrorAction SilentlyContinue
    $oldTemp, $oldTmp = $env:TEMP, $env:TMP
    if ($Temp) { $env:TEMP = $Temp; $env:TMP = $Temp }
    $outs = @()
    for ($i = 0; $i -lt $Times; $i++) { $outs += ((& $Exe $id 2>&1) | Out-String).Trim() }
    $env:TEMP, $env:TMP = $oldTemp, $oldTmp
    $new = @(Get-Vbs | Where-Object { $before -notcontains $_.FullName })
    $where = ($new | ForEach-Object { $_.DirectoryName } | Sort-Object -Unique) -join ','
    "W3-${Name}: cscript $(Probe-Cscript) | runs=$Times new_vbs_left=$($new.Count) in=[$where] shortcut_created=$(Test-Path -LiteralPath $lnk) | outputs: $($outs -join ' || ')"
    & $Teardown
    Remove-Item -LiteralPath $lnk -ErrorAction SilentlyContinue
}
$none = {}
$ifeoKeys = @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\cscript.exe',
              'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\cscript.exe')
$ifeoOn = { foreach ($k in $ifeoKeys) { New-Item -Force $k | Out-Null; Set-ItemProperty $k Debugger 'C:\r17407-absent\nodebugger.exe' } }
$ifeoOff = { foreach ($k in $ifeoKeys) { Remove-Item -Recurse -Force $k -ErrorAction SilentlyContinue } }
$srp = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Safer\CodeIdentifiers'
$srpExisted = Test-Path $srp
$srpOn = {
    New-Item -Force $srp | Out-Null
    Set-ItemProperty $srp DefaultLevel 0x40000 -Type DWord
    Set-ItemProperty $srp TransparentEnabled 1 -Type DWord
    Set-ItemProperty $srp PolicyScope 0 -Type DWord
    Set-ItemProperty $srp AuthenticodeEnabled 0 -Type DWord
    foreach ($p in "$env:windir\System32\cscript.exe", "$env:windir\SysWOW64\cscript.exe") {
        $k = "$srp\0\Paths\{$([guid]::NewGuid())}"
        New-Item -Force $k | Out-Null
        Set-ItemProperty $k ItemData $p
        Set-ItemProperty $k SaferFlags 0 -Type DWord
    }
}
$srpOff = { Remove-Item -Recurse -Force $srp -ErrorAction SilentlyContinue }
$wsh = 'HKCU:\Software\Microsoft\Windows Script Host\Settings'
$wshOn = { New-Item -Force $wsh | Out-Null; Set-ItemProperty $wsh Enabled 0 -Type DWord }
$wshOff = { Remove-ItemProperty $wsh Enabled -ErrorAction SilentlyContinue }

"W3-env: exe=$(Split-Path -Leaf $Exe) temp_has_special=$($env:TEMP -match '[&@^]') existing_vbs=$(@(Get-Vbs).Count) srp_preexisting=$srpExisted"
Run-Case 'normal' 1 $none $none ''
Run-Case 'ifeo-blocked' 3 $ifeoOn $ifeoOff ''
Run-Case 'ifeo-blocked-temp-with-@' 2 $ifeoOn $ifeoOff $atTemp
if (-not $srpExisted) { Run-Case 'srp-path-rule-blocked' 3 $srpOn $srpOff '' }
Run-Case 'wsh-disabled-nonzero-exit' 2 $wshOn $wshOff ''
Run-Case 'normal-after' 1 $none $none ''
"W3-leftover-names: $((@(Get-Vbs) | ForEach-Object { $_.FullName }) -join ', ')"

# (c) create_shortcut with TEMP on a full volume: does write_vbs leave its script behind?
# A 24 MB VHD is formatted FAT (4 KB clusters) as T:, T:\t is made, and the rest of the volume is filled.
# create_shortcut (through the r17407_shortcut example) then runs with TMP/TEMP = T:\t.
param([string] $Exe)
$ErrorActionPreference = 'Continue'
$vhd = "$env:RUNNER_TEMP\tiny.vhd"
$dp = "$env:RUNNER_TEMP\dp.txt"
function Count-Vbs { @(Get-ChildItem T:\t -Filter '*.vbs' -Force -ErrorAction SilentlyContinue) }
@"
create vdisk file="$vhd" maximum=24 type=fixed
select vdisk file="$vhd"
attach vdisk
create partition primary
format fs=fat unit=4096 quick label=TINY
assign letter=T
"@ | Set-Content -Encoding ascii $dp
diskpart /s $dp | Select-String -Pattern 'successfully|error|Error' | ForEach-Object { "  diskpart: $_" }
if (-not (Test-Path T:\)) { Write-Output 'C-setup: T: not mounted'; exit 0 }
New-Item -ItemType Directory T:\t | Out-Null
$vol = Get-Volume -DriveLetter T
"C-volume: fs=$($vol.FileSystem) size=$($vol.Size) free=$($vol.SizeRemaining)"

$env:TMP = 'T:\t'; $env:TEMP = 'T:\t'
$out = & $Exe 123456789 2>&1
"C-free-space: $out | vbs_left=$((Count-Vbs).Count)"

fsutil file createnew T:\fill.bin ((Get-Volume -DriveLetter T).SizeRemaining) | Out-Null
"C-filled: free=$((Get-Volume -DriveLetter T).SizeRemaining)"
for ($i = 1; $i -le 3; $i++) {
    $out = & $Exe 123456789 2>&1
    $left = Count-Vbs
    "C-full-volume run ${i}: $out | vbs_left=$($left.Count) sizes=$(($left | ForEach-Object { $_.Length }) -join ',')"
}
Remove-Item T:\fill.bin -Force
"C-after-free: free=$((Get-Volume -DriveLetter T).SizeRemaining)"
$out = & $Exe 123456789 2>&1
"C-free-again: $out | vbs_left=$((Count-Vbs).Count)"
@"
select vdisk file="$vhd"
detach vdisk
"@ | Set-Content -Encoding ascii $dp
diskpart /s $dp | Out-Null

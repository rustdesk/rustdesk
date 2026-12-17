# Garante execucao como Administrador
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

$ErrorActionPreference = "Stop"
$ConfigString = "==Qfi0DM3EFMF9WWDdWVDRkNzV0Upd1TVJlQpVXQ2VTYaBzTGBFMLh0dkFlM4BjdiojI5V2aiwiIiojIpBXYiwiIiojI5FGblJnIsISbvNmLj9GZy9mZulmLuBndiojI0N3boJye"
$Brand = "Infordoc"
$ReleaseTag = "test/brand-ci"
$AssetName = "rustdesk-1.5.5-x86_64.exe"
# Pacote RDPKG (custom.txt assinado com servidor + executavel interno Infordoc.exe), injetado no executavel baixado
# Inclui printer_driver_adapter.dll vazio: o adaptador encerra o processo com exit(3) quando a marca nao e RustDesk
$PackageB64 = "cnVzdGRlc2sAAAAMLlxjdXN0b20udHh0AAABURu3ATgUodLH6TwPp75TDDanAnw2oWakdYMDjTAgSdKAl3GccQI9XwxZkkNOPPmHL7r2fRF/fW1Xh2vKR+dar4JbyN0JN+UKl9gzhPYbW6HWrp759f4WJqdnTomptvd/59WQ9G9/o8ZucDks3sIn7erQabaPC0riTq3BzMjjnyduKSfoPSeUKnL5F9Z/L4t4YPvYU8UCyAnMjCCLEaivGlly7ww8cQtho0xY54Faix5qo2URd5RkvbTiSRXxBNNKQ200Jav6RC65LFkuNfSghh0s+vyJoQdLap4b9GAHBfG8uj+ywCTFFqhsB3iEcBwtCI8vOzmz7R3E5R3k4yNcPS7zcgG10XyfZwwDI2yVyyLOTglyTwnIYVrpBMMOFp+a7aNe2o9RDkCWLmlocVqjMVgW3qea1X5hiGpqRfoa/cI6zClxPyKJrhuJgo2yeIx0Qgs2YzliOGE5YjUzNzU5MWI0NTlhMmVjMTQ0ZWExOTU1ZQAAABwuXHByaW50ZXJfZHJpdmVyX2FkYXB0ZXIuZGxsAAAAATtkNDFkOGNkOThmMDBiMjA0ZTk4MDA5OThlY2Y4NDI3ZXJ1c3RkZXNrLlxJbmZvcmRvYy5leGU="
# Pasta dedicada: o instalador copia a pasta inteira do executavel, nunca o %TEMP% todo
$SetupDir = "$env:TEMP\$Brand-setup"
$TempExe = "$SetupDir\$AssetName"
$InstallPath = "$env:ProgramFiles\$Brand\$Brand.exe"

try {
    Write-Host "1. Baixando $AssetName ($ReleaseTag) do fork..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    if (-not [Environment]::Is64BitOperatingSystem) { throw "Este script suporta apenas Windows 64-bit." }
    $DownloadUrl = "https://github.com/infordoc/rustdesk/releases/download/$([Uri]::EscapeDataString($ReleaseTag))/$AssetName"

    Remove-Item -Path $SetupDir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $SetupDir | Out-Null
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempExe -UseBasicParsing

    if (-not ('InfordocResWriter' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class InfordocResWriter {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr BeginUpdateResourceW(string file, bool deleteExisting);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool UpdateResourceW(IntPtr update, IntPtr type, string name, ushort lang, byte[] data, uint size);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool EndUpdateResourceW(IntPtr update, bool discard);
    public static void Write(string file, string name, byte[] data) {
        IntPtr h = BeginUpdateResourceW(file, false);
        if (h == IntPtr.Zero) throw new IOException("BeginUpdateResource falhou: " + Marshal.GetLastWin32Error());
        if (!UpdateResourceW(h, (IntPtr)10, name, 1033, data, (uint)data.Length)) { EndUpdateResourceW(h, true); throw new IOException("UpdateResource falhou: " + Marshal.GetLastWin32Error()); }
        if (!EndUpdateResourceW(h, false)) throw new IOException("EndUpdateResource falhou: " + Marshal.GetLastWin32Error());
    }
}
'@
    }
    [InfordocResWriter]::Write($TempExe, 'RDPKG', [Convert]::FromBase64String($PackageB64))

    Write-Host "2. Instalando o $Brand silenciosamente..." -ForegroundColor Cyan
    # Copias portateis da mesma marca seguram o pipe IPC e impedem o servico de conectar
    Get-Process | Where-Object { $_.Path -like "$env:LOCALAPPDATA\*" -and $_.Path -match "\\($Brand|rustdesk)\.exe$" } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $TempExe -ArgumentList "--silent-install" | Out-Null

    # O instalador pode nao encerrar (inicia o app), entao aguarda o arquivo instalado em vez do processo
    $Deadline = (Get-Date).AddMinutes(5)
    while (-not (Test-Path $InstallPath) -and (Get-Date) -lt $Deadline) { Start-Sleep -Seconds 2 }
    if (-not (Test-Path $InstallPath)) { throw "$Brand nao foi encontrado em $InstallPath apos a instalacao." }

    # Aguarda o servico ser registrado pelo instalador
    Start-Sleep -Seconds 5

    Write-Host "3. Aplicando configuracoes do servidor privado..." -ForegroundColor Cyan
    $ConfigProc = Start-Process -FilePath $InstallPath -ArgumentList "--config `"$ConfigString`"" -PassThru
    $ConfigProc | Wait-Process -Timeout 30 -ErrorAction SilentlyContinue

    Write-Host "4. Reiniciando o servico $Brand..." -ForegroundColor Cyan
    if (Get-Service -Name $Brand -ErrorAction SilentlyContinue) { Restart-Service -Name $Brand -Force }

    Write-Host "5. Abrindo o $Brand..." -ForegroundColor Cyan
    # Abre via explorer para o app nao ficar filho do console e fechar junto com ele
    Start-Process -FilePath "explorer.exe" -ArgumentList "`"$InstallPath`""

}
catch {
    Write-Host "`nERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Read-Host "`nPressione Enter para fechar"
}
finally {
    # Limpa a pasta temporaria do instalador
    Remove-Item -Path $SetupDir -Recurse -Force -ErrorAction SilentlyContinue
}

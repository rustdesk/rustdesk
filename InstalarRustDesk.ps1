$ErrorActionPreference = "Stop"
$ConfigString = "==Qfi0DM3EFMF9WWDdWVDRkNzV0Upd1TVJlQpVXQ2VTYaBzTGBFMLh0dkFlM4BjdiojI5V2aiwiIiojIpBXYiwiIiojI5FGblJnIsISbvNmLj9GZy9mZulmLuBndiojI0N3boJye"
$TempExe = "$env:TEMP\rustdesk-latest.exe"
$AppDir = "$env:LOCALAPPDATA\Infordoc\RustDesk"
$AppPath = "$AppDir\rustdesk.exe"
$ShortcutName = "Infordoc - Suporte Remoto.lnk"

try {
    Write-Host "1. Buscando o release mais recente do RustDesk no GitHub..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    # Le a tag pelo redirecionamento de /releases/latest; a API do GitHub retorna 403 por limite de requisicoes
    $Req = [System.Net.HttpWebRequest]::Create("https://github.com/rustdesk/rustdesk/releases/latest")
    $Req.AllowAutoRedirect = $false
    $Req.UserAgent = "PowerShell"
    $Res = $Req.GetResponse()
    $Location = $Res.Headers["Location"]
    $Res.Close()

    $Tag = ($Location -split "/")[-1]
    if (-not $Tag) { throw "Nao foi possivel identificar a versao mais recente do RustDesk." }
    $Version = $Tag.TrimStart("v")

    if (-not [Environment]::Is64BitOperatingSystem) { throw "Este script suporta apenas Windows 64-bit." }
    $FileName = "rustdesk-$Version-x86_64.exe"
    $DownloadUrl = "https://github.com/rustdesk/rustdesk/releases/download/$Tag/$FileName"

    Write-Host "2. Baixando $FileName ($Tag)..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempExe -UseBasicParsing

    Write-Host "3. Instalando o RustDesk em $AppDir..." -ForegroundColor Cyan
    # Encerra apenas a copia instalada por este script, sem afetar o RustDesk original
    Get-Process -Name "rustdesk" -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $AppPath } | Stop-Process -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
    Copy-Item -Path $TempExe -Destination $AppPath -Force

    Write-Host "4. Aplicando configuracoes do servidor privado..." -ForegroundColor Cyan
    $ConfigProc = Start-Process -FilePath $AppPath -ArgumentList "--config `"$ConfigString`"" -PassThru
    $ConfigProc | Wait-Process -Timeout 30 -ErrorAction SilentlyContinue

    Write-Host "5. Criando atalhos '$ShortcutName'..." -ForegroundColor Cyan
    $Shell = New-Object -ComObject WScript.Shell
    $Locations = @(
        [Environment]::GetFolderPath("Desktop"),
        [Environment]::GetFolderPath("Programs")
    )
    foreach ($Location in $Locations) {
        $Shortcut = $Shell.CreateShortcut((Join-Path $Location $ShortcutName))
        $Shortcut.TargetPath = $AppPath
        $Shortcut.WorkingDirectory = $AppDir
        $Shortcut.Arguments = "--noinstall"
        $Shortcut.IconLocation = "$AppPath,0"
        $Shortcut.Save()
    }

    Write-Host "6. Abrindo o RustDesk..." -ForegroundColor Cyan
    Start-Process -FilePath $AppPath -ArgumentList "--noinstall"

}
catch {
    Write-Host "`nERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Read-Host "`nPressione Enter para fechar"
}
finally {
    # Limpa o instalador temporario
    Remove-Item -Path $TempExe -Force -ErrorAction SilentlyContinue
}
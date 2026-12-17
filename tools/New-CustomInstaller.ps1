<#
Gera um instalador do RustDesk com a configuracao do servidor (e opcionalmente o custom.txt assinado) ja embutidos.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$ServerHost,
    [string]$Relay = "",
    [string]$Api = "",
    [Parameter(Mandatory)] [string]$ServerKey,
    [string]$Brand = "Infordoc",
    [string]$RepoOwner = "infordoc",
    [string]$RepoName = "rustdesk",
    [string]$SeedFile = "",
    [string]$PythonExe = "python",
    [string]$CustomTxtPath = "",
    [string]$OutputPath = "",
    [string]$ReleaseTag = "",
    [string]$AssetName = ""
)

$ErrorActionPreference = "Stop"

if ($Brand -notmatch '^[A-Za-z0-9_][A-Za-z0-9_-]*$' -or $Brand -ieq "RustDesk") { throw "Brand invalido: use letras, numeros, _ ou - (nao use RustDesk)." }
if ($RepoOwner -notmatch '^[A-Za-z0-9._-]+$') { throw "RepoOwner invalido." }
if ($RepoName -notmatch '^[A-Za-z0-9._-]+$') { throw "RepoName invalido." }

function ConvertTo-JsonValue([string]$Value) { $Value.Replace('\', '\\').Replace('"', '\"') }

$Json = '{"host":"' + (ConvertTo-JsonValue $ServerHost) + '","relay":"' + (ConvertTo-JsonValue $Relay) +
        '","api":"' + (ConvertTo-JsonValue $Api) + '","key":"' + (ConvertTo-JsonValue $ServerKey) + '"}'
$Base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Json))
$Chars = $Base64.ToCharArray()
[Array]::Reverse($Chars)
$ConfigString = -join $Chars

# Sem custom.txt a marca seria RustDesk e a instalacao colidiria com o original.
if (-not $SeedFile -and -not $CustomTxtPath) { throw "Informe -SeedFile (assina o custom.txt da marca) ou -CustomTxtPath." }

$CustomTxtB64 = ""
if ($SeedFile) {
    if (-not (Test-Path -LiteralPath $SeedFile)) { throw "Seed nao encontrada: $SeedFile" }
    $SignedPath = Join-Path ([IO.Path]::GetTempPath()) ("custom-" + [Guid]::NewGuid().ToString("N") + ".txt")
    try {
        & $PythonExe (Join-Path $PSScriptRoot "sign_custom_client.py") --seed-file $SeedFile --app-name $Brand --out $SignedPath
        if ($LASTEXITCODE -ne 0) { throw "Falha ao assinar o custom.txt (codigo $LASTEXITCODE)." }
        $CustomTxtB64 = (Get-Content -Raw -LiteralPath $SignedPath).Trim()
    }
    finally { Remove-Item -LiteralPath $SignedPath -Force -ErrorAction SilentlyContinue }
}
elseif ($CustomTxtPath) {
    if (-not (Test-Path -LiteralPath $CustomTxtPath)) { throw "custom.txt nao encontrado: $CustomTxtPath" }
    $CustomTxtB64 = (Get-Content -Raw -LiteralPath $CustomTxtPath).Trim()
}

if (-not $OutputPath) { $OutputPath = Join-Path (Get-Location) "Instalar-$Brand.ps1" }

$Template = @'
$ErrorActionPreference = "Stop"
$ConfigString = "__CONFIG__"
$CustomTxt = "__CUSTOM_TXT__"
$BrandName = "__BRAND__"
$ReleaseTag = "__RELEASE_TAG__"
$AssetName = "__ASSET_NAME__"
# Pasta dedicada: o instalador copia a pasta inteira do executavel, nunca o %TEMP% todo
$SetupDir = "$env:TEMP\__BRAND__-setup"
$TempExe = "$SetupDir\rustdesk-latest.exe"
$InstallPath = "$env:ProgramFiles\__BRAND__\__BRAND__.exe"

try {
    Write-Host "1. Buscando o release mais recente do RustDesk no GitHub..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    if ($ReleaseTag) {
        $Tag = $ReleaseTag
    }
    else {
        # Le a tag pelo redirecionamento de /releases/latest (ignora pre-releases); a API do GitHub retorna 403 por limite de requisicoes
        $Req = [System.Net.HttpWebRequest]::Create("https://github.com/__REPO_OWNER__/__REPO_NAME__/releases/latest")
        $Req.AllowAutoRedirect = $false
        $Req.UserAgent = "PowerShell"
        $Res = $Req.GetResponse()
        $Location = $Res.Headers["Location"]
        $Res.Close()

        if (-not $Location -or $Location -notmatch '/releases/tag/') { throw "Nenhum release publicado em __REPO_OWNER__/__REPO_NAME__." }
        $Tag = ($Location -split "/")[-1]
    }
    $Version = $Tag.TrimStart("v")

    if (-not [Environment]::Is64BitOperatingSystem) { throw "Este instalador suporta apenas Windows 64-bit." }
    $FileName = if ($AssetName) { $AssetName } else { "rustdesk-$Version-x86_64.exe" }
    $DownloadUrl = "https://github.com/__REPO_OWNER__/__REPO_NAME__/releases/download/$Tag/$FileName"

    Write-Host "2. Baixando $FileName ($Tag)..." -ForegroundColor Cyan
    Remove-Item -Path $SetupDir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $SetupDir | Out-Null
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempExe -UseBasicParsing
    if ($CustomTxt) { Set-Content -Path (Join-Path $SetupDir "custom.txt") -Value $CustomTxt -Encoding ASCII }

    Write-Host "3. Instalando $BrandName silenciosamente..." -ForegroundColor Cyan
    Start-Process -FilePath $TempExe -ArgumentList "--silent-install" | Out-Null

    # O instalador pode nao encerrar (inicia o app), entao aguarda o arquivo instalado em vez do processo
    $Deadline = (Get-Date).AddMinutes(5)
    while (-not (Test-Path $InstallPath) -and (Get-Date) -lt $Deadline) { Start-Sleep -Seconds 2 }
    if (-not (Test-Path $InstallPath)) { throw "$BrandName nao foi encontrado em $InstallPath apos a instalacao." }
    Start-Sleep -Seconds 5

    Write-Host "4. Aplicando configuracoes do servidor privado..." -ForegroundColor Cyan
    $ConfigProc = Start-Process -FilePath $InstallPath -ArgumentList "--config `"$ConfigString`"" -PassThru
    $ConfigProc | Wait-Process -Timeout 30 -ErrorAction SilentlyContinue

    Write-Host "5. Reiniciando o servico $BrandName..." -ForegroundColor Cyan
    if (Get-Service -Name "__BRAND__" -ErrorAction SilentlyContinue) { Restart-Service -Name "__BRAND__" -Force }

    Write-Host "6. Abrindo $BrandName..." -ForegroundColor Cyan
    Start-Process -FilePath "explorer.exe" -ArgumentList "`"$InstallPath`""
}
catch {
    Write-Host "`nERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Read-Host "`nPressione Enter para fechar"
}
finally {
    Remove-Item -Path $SetupDir -Recurse -Force -ErrorAction SilentlyContinue
}
'@

$Content = $Template.Replace('__CONFIG__', $ConfigString).Replace('__CUSTOM_TXT__', $CustomTxtB64).
    Replace('__BRAND__', $Brand).Replace('__REPO_OWNER__', $RepoOwner).Replace('__REPO_NAME__', $RepoName).
    Replace('__RELEASE_TAG__', $ReleaseTag).Replace('__ASSET_NAME__', $AssetName)

Set-Content -LiteralPath $OutputPath -Value $Content -Encoding UTF8
Write-Host "Instalador gerado: $OutputPath"

<#
Gera <Brand>-install.exe: o executavel do release do fork com o pacote RDPKG da marca injetado
(custom.txt assinado com servidor e opcoes, executavel interno <Brand>.exe e printer_driver_adapter.dll vazio).

Uso:
    .\tools\New-BrandedInstaller.ps1                  # InforDesk, servidor padrao
    .\tools\New-BrandedInstaller.ps1 -Brand OutraMarca
#>
[CmdletBinding()]
param(
    [string]$Brand = "InforDesk",
    # Mesmo formato do --config: base64 do JSON {host, relay, api, key}, invertido
    [string]$ConfigString = "==Qfi0DM3EFMF9WWDdWVDRkNzV0Upd1TVJlQpVXQ2VTYaBzTGBFMLh0dkFlM4BjdiojI5V2aiwiIiojIpBXYiwiIiojI5FGblJnIsISbvNmLj9GZy9mZulmLuBndiojI0N3boJye",
    [string]$SeedFile = "$env:USERPROFILE\.rustdesk-fork-keys\infordoc-signing-seed.b64",
    [string]$PythonExe = "python",
    [string]$RepoOwner = "infordoc",
    [string]$RepoName = "rustdesk",
    [string]$ReleaseTag = "test/brand-ci",
    [string]$AssetName = "rustdesk-1.5.5-x86_64.exe",
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"

if ($Brand -notmatch '^[A-Za-z0-9_][A-Za-z0-9_-]*$' -or $Brand -ieq "RustDesk") { throw "Brand invalido: use letras, numeros, _ ou - (nao use RustDesk)." }
if (-not (Test-Path -LiteralPath $SeedFile)) { throw "Seed nao encontrada: $SeedFile" }
& $PythonExe -c "import brotli, nacl" 2>$null
if ($LASTEXITCODE -ne 0) { throw "Instale as dependencias: $PythonExe -m pip install brotli pynacl" }

$Chars = $ConfigString.ToCharArray()
[Array]::Reverse($Chars)
$Server = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(-join $Chars)) | ConvertFrom-Json
if (-not $Server.host -or -not $Server.key) { throw "ConfigString sem host ou key." }

$RepoRoot = Split-Path $PSScriptRoot -Parent
if (-not $OutputDir) { $OutputDir = Join-Path $RepoRoot "dist" }
$Work = Join-Path ([IO.Path]::GetTempPath()) ("branded-" + [Guid]::NewGuid().ToString("N"))
$PkgDir = Join-Path $Work "pkg"
New-Item -ItemType Directory -Path $PkgDir -Force | Out-Null

try {
    Write-Host "1. Assinando custom.txt de $Brand..." -ForegroundColor Cyan
    $Extra = [ordered]@{
        'default-settings'  = [ordered]@{
            'custom-rendezvous-server' = $Server.host
            'relay-server'             = $Server.relay
            'api-server'               = $Server.api
            'key'                      = $Server.key
            'hide-powered-by-me'       = 'Y'
            'hide-stop-service'        = 'Y'
        }
        # Sem servico a interface encerra; forca a criacao do servico mesmo se stop-service ficou salvo
        'override-settings' = [ordered]@{ 'stop-service' = '' }
    }
    $ExtraFile = Join-Path $Work "extra.json"
    [IO.File]::WriteAllText($ExtraFile, ($Extra | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
    & $PythonExe (Join-Path $PSScriptRoot "sign_custom_client.py") --seed-file $SeedFile --app-name $Brand --extra-json $ExtraFile --out (Join-Path $PkgDir "custom.txt")
    if ($LASTEXITCODE -ne 0) { throw "Falha ao assinar o custom.txt." }

    # O adaptador de impressao encerra o processo com exit(3) quando a marca nao e RustDesk
    [IO.File]::WriteAllBytes((Join-Path $PkgDir "printer_driver_adapter.dll"), [byte[]]@())

    Write-Host "2. Gerando pacote RDPKG..." -ForegroundColor Cyan
    $Blob = Join-Path $Work "package.bin"
    & $PythonExe (Join-Path $RepoRoot "libs\portable\generate.py") -f $PkgDir -e "$Brand.exe" --package $Blob | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Falha ao gerar o pacote." }

    Write-Host "3. Baixando $AssetName ($ReleaseTag)..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $BaseExe = Join-Path $Work $AssetName
    $Url = "https://github.com/$RepoOwner/$RepoName/releases/download/$([Uri]::EscapeDataString($ReleaseTag))/$AssetName"
    Invoke-WebRequest -Uri $Url -OutFile $BaseExe -UseBasicParsing

    Write-Host "4. Injetando o pacote no executavel..." -ForegroundColor Cyan
    if (-not ('BrandedResWriter' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class BrandedResWriter {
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
    [BrandedResWriter]::Write($BaseExe, 'RDPKG', [IO.File]::ReadAllBytes($Blob))

    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    # O nome terminando em install.exe faz o duplo clique instalar em vez de abrir em modo portatil
    $Output = Join-Path $OutputDir "$Brand-install.exe"
    Copy-Item -LiteralPath $BaseExe -Destination $Output -Force

    Write-Host "Instalador gerado: $Output" -ForegroundColor Green
    Write-Host "SHA-256: $((Get-FileHash -LiteralPath $Output -Algorithm SHA256).Hash)"
}
finally {
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

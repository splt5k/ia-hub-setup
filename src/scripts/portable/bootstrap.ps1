$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$app = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$work = Split-Path $app -Parent
$env:UV_INSTALL_DIR = Join-Path $work 'uv'
$env:UV_PYTHON_INSTALL_DIR = Join-Path $work 'python'
$env:UV_CACHE_DIR = Join-Path $work 'cache'
$env:UV_PYTHON_PREFERENCE = 'only-managed'
$env:UV_NO_MODIFY_PATH = '1'
$env:UV_LINK_MODE = 'copy'
$download = Join-Path $work 'uv-install.ps1'
$env:TEMP = Join-Path $work 'tmp'
$env:TMP = $env:TEMP
New-Item -ItemType Directory -Force $env:TEMP | Out-Null
Write-Host 'Preparando o instalador temporario do IA-Hub...'

$uv = $null
$installedHub = if ($env:IA_HUB_INSTALL_DIR) { $env:IA_HUB_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'IA-Hub' }
$uvCandidates = @(
    (Join-Path $installedHub '.tools\uv\uv.exe'),
    (Join-Path $env:USERPROFILE '.local\bin\uv.exe')
)
foreach ($c in $uvCandidates) {
    if (Test-Path -LiteralPath $c) { $uv = $c; break }
}
if (-not $uv) {
    $cmdUv = Get-Command uv.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmdUv) { $uv = $cmdUv.Source }
}

if (-not $uv) {
    $ok = $false
    for ($i = 1; $i -le 3; $i++) {
        try {
            Invoke-WebRequest 'https://astral.sh/uv/0.11.24/install.ps1' -UseBasicParsing -TimeoutSec 45 -OutFile $download
            Import-Module Microsoft.PowerShell.Security -ErrorAction Stop
            & $download
            if (Test-Path -LiteralPath (Join-Path $env:UV_INSTALL_DIR 'uv.exe')) {
                $uv = Join-Path $env:UV_INSTALL_DIR 'uv.exe'
                $ok = $true
                break
            }
        } catch {
            if ($i -eq 3) { throw }
            Start-Sleep -Seconds (2 * $i)
        }
    }
    if (-not $ok) { throw 'Falha ao preparar uv.' }
}

$env:PATH = (Split-Path $uv -Parent) + ';' + $env:PATH
$arguments = @()
if ($env:IA_HUB_PORTABLE_MODE) { $arguments += $env:IA_HUB_PORTABLE_MODE }
& $uv run --no-project --python 3.11 -- python (Join-Path $app 'scripts\portable\entry.py') @arguments
exit $LASTEXITCODE

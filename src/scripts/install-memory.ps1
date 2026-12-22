param([switch]$RuntimeOnly, [switch]$SkipRuntime)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:UV_LINK_MODE = 'copy'
$env:HF_HUB_DISABLE_SYMLINKS_WARNING = '1'
$hub = Split-Path $PSScriptRoot -Parent
$venvDir = Join-Path $hub '.memory-runtime'
$runtime = Join-Path $venvDir 'Scripts\python.exe'
. (Join-Path $PSScriptRoot 'bootstrap.ps1')
Assert-HubServiceOwnership

function Test-HubRuntime([string]$pyExe) {
    if (-not (Test-Path -LiteralPath $pyExe)) { return $false }
    try {
        $null = & $pyExe -c "import sys; print(sys.version_info[:2])" 2>$null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Remove-DirWithRetry([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    for ($i = 1; $i -le 5; $i++) {
        try {
            Remove-Item -LiteralPath $path -Recurse -Force
            return
        } catch {
            if ($i -eq 5) {
                $stale = "${path}.broken-" + (Get-Date -Format 'yyyyMMddHHmmss')
                Rename-Item -LiteralPath $path -NewName (Split-Path $stale -Leaf) -ErrorAction SilentlyContinue
                return
            }
            Start-Sleep -Seconds $i
        }
    }
}

if (-not $SkipRuntime -or -not (Test-HubRuntime $runtime)) {
    $uv = Ensure-HubUv
    Write-HubEvent 'runtime' 'running'
    if (-not (Test-HubRuntime $runtime)) {
        if (Test-Path -LiteralPath $venvDir) {
            Write-Host 'Runtime de memoria incompleto detectado; recriando...'
            Remove-DirWithRetry $venvDir
        }
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            & $uv venv --python 3.11 $venvDir
            if ($LASTEXITCODE -eq 0 -and (Test-HubRuntime $runtime)) { break }
            if ($attempt -eq 3) { throw 'Falha ao criar o runtime de memória.' }
            Remove-DirWithRetry $venvDir
            Start-Sleep -Seconds (2 * $attempt)
        }
    }

    $reqFile = Join-Path $PSScriptRoot 'memory\requirements.lock'
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        & $uv pip install --no-progress --python $runtime -r $reqFile
        if ($LASTEXITCODE -eq 0) { break }
        if ($attempt -eq 3) { throw 'Falha ao instalar dependências da memória.' }
        Start-Sleep -Seconds (3 * $attempt)
    }
    Write-HubEvent 'runtime' 'done'
}
if ($RuntimeOnly) { return }
Write-HubEvent 'memory' 'running'
& $runtime (Join-Path $PSScriptRoot 'memory\entry.py') install
if ($LASTEXITCODE -ne 0) { throw 'Falha ao integrar a memória aos ambientes.' }
Write-HubEvent 'memory' 'done'
& (Join-Path $PSScriptRoot 'sync.ps1')
Write-Host 'Preparando e verificando a busca semantica (primeiro inicio baixa o modelo)...'
Write-HubEvent 'validate' 'running'
& $runtime (Join-Path $PSScriptRoot 'memory\entry.py') doctor
if ($LASTEXITCODE -ne 0) { throw 'Falha na verificacao da memoria; instalacao incompleta.' }
Write-HubEvent 'validate' 'done'

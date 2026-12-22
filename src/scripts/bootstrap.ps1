# Functions only: safe to dot-source for diagnostics/tests.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$script:HubRoot = Split-Path $PSScriptRoot -Parent

function Invoke-HubDownload([string]$url, [string]$outFile, [int]$timeoutSec = 45, [int]$retries = 3) {
    $lastError = $null
    for ($i = 1; $i -le $retries; $i++) {
        try {
            Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $timeoutSec -OutFile $outFile
            return
        } catch {
            $lastError = $_
            if ($i -lt $retries) { Start-Sleep -Seconds (2 * $i) }
        }
    }
    throw "Falha ao baixar $url apos $retries tentativas: $($lastError.Exception.Message)"
}

function Invoke-HubProcess([string]$exe, [string[]]$argList, [int]$timeoutSec = 180) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = (($argList | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } else { $_ }
    }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        $proc.StandardInput.Close()
        # Leitura assincrona na thread principal evita crash do PS 5.1 (PSInvalidOperationException)
        # que ocorre ao invocar event handlers de stdout/stderr em thread do ThreadPool sem Runspace.
        $outTask = $proc.StandardOutput.ReadLineAsync()
        $errTask = $proc.StandardError.ReadLineAsync()
        $deadline = [DateTime]::UtcNow.AddSeconds($timeoutSec)
        $exitDrainDeadline = $null
        while ($true) {
            $didWork = $false
            if ($null -ne $outTask -and $outTask.IsCompleted) {
                $didWork = $true
                $line = $outTask.GetAwaiter().GetResult()
                if ($null -eq $line) {
                    $outTask = $null
                } else {
                    [Console]::Out.WriteLine($line)
                    $outTask = $proc.StandardOutput.ReadLineAsync()
                }
            }
            if ($null -ne $errTask -and $errTask.IsCompleted) {
                $didWork = $true
                $line = $errTask.GetAwaiter().GetResult()
                if ($null -eq $line) {
                    $errTask = $null
                } else {
                    [Console]::Out.WriteLine($line)
                    $errTask = $proc.StandardError.ReadLineAsync()
                }
            }
            if ($proc.HasExited) {
                if ($null -eq $outTask -and $null -eq $errTask) { break }
                if ($null -eq $exitDrainDeadline) { $exitDrainDeadline = [DateTime]::UtcNow.AddSeconds(3) }
                if ([DateTime]::UtcNow -ge $exitDrainDeadline) { break }
            } elseif ([DateTime]::UtcNow -ge $deadline) {
                try { & taskkill.exe /PID $proc.Id /T /F 2>$null | Out-Null } catch {}
                try { $proc.Kill() } catch {}
                throw "Processo $exe excedeu o limite de ${timeoutSec}s e foi encerrado."
            }
            if (-not $didWork) { Start-Sleep -Milliseconds 25 }
        }
        if (-not $proc.HasExited) { $proc.WaitForExit() }
        return [int]$proc.ExitCode
    } finally {
        $proc.Dispose()
    }
}

function Write-HubEvent($phase, $status) {
    if ($env:IA_HUB_UI_WORKER -eq '1') { Write-Host ('IA_HUB_EVENT:' + (@{phase=$phase;status=$status} | ConvertTo-Json -Compress)) }
}

function Update-HubPath {
    $extra = @(
        "$env:USERPROFILE\.local\bin",
        "$env:LOCALAPPDATA\agy\bin",
        "$env:LOCALAPPDATA\Programs\Antigravity CLI",
        "$env:LOCALAPPDATA\IA-Hub\bin",
        "$script:HubRoot\bin",
        "$script:HubRoot\.tools\uv",
        "$env:APPDATA\npm",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links",
        "$env:LOCALAPPDATA\Microsoft\WindowsApps"
    )
    $paths = ($extra + @($env:PATH, [Environment]::GetEnvironmentVariable('PATH','User'), [Environment]::GetEnvironmentVariable('PATH','Machine'))) -join ';'
    $env:PATH = (($paths -split ';' | Where-Object { $_ } | Select-Object -Unique) -join ';')
}

function Find-HubUv {
    Update-HubPath
    $localUv = Join-Path $script:HubRoot '.tools\uv\uv.exe'
    if (Test-Path -LiteralPath $localUv) { return $localUv }
    $cmd = Get-Command uv.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
}

function Invoke-HubUvInstaller {
    $dir = Join-Path $script:HubRoot '.tools\uv'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir 'install.ps1'
    Invoke-HubDownload 'https://astral.sh/uv/0.11.24/install.ps1' $file
    $oldDir = $env:UV_INSTALL_DIR; $oldPath = $env:UV_NO_MODIFY_PATH
    try {
        $env:UV_INSTALL_DIR = $dir; $env:UV_NO_MODIFY_PATH = '1'
        & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $file | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'uv installer failed.' }
    } finally { $env:UV_INSTALL_DIR = $oldDir; $env:UV_NO_MODIFY_PATH = $oldPath }
}

function Ensure-HubUv {
    $uv = Find-HubUv
    if (-not $uv) { Invoke-HubUvInstaller; $uv = Find-HubUv }
    if (-not $uv) { throw 'uv unavailable after installation.' }
    return $uv
}

function Find-HubWinget {
    Update-HubPath
    $command = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $command) { return $false }
    try {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $null = & $command.Source --version 2>$null
            return ($LASTEXITCODE -eq 0)
        } finally {
            $ErrorActionPreference = $prev
        }
    } catch {
        return $false
    }
}

function Invoke-HubWingetInstaller {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
    $get = Get-Module PowerShellGet -ListAvailable | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $get -or $get.Version -lt [version]'2.2.5') {
        Install-Module PowerShellGet -Repository PSGallery -Scope CurrentUser -Force -AllowClobber
    }
    # Fresh process loads updated PowerShellGet, not the inbox 1.x already in memory.
    $command = '$ErrorActionPreference="Stop"; [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; Import-Module PowerShellGet -MinimumVersion 2.2.5 -Force; Install-Module Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force; Import-Module Microsoft.WinGet.Client; Repair-WinGetPackageManager -Latest -ErrorAction Stop'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Microsoft WinGet bootstrap failed; check Windows App Installer policies.' }
}

function Ensure-HubWinget {
    if (Find-HubWinget) { return }
    if ($script:HubWingetError) { throw $script:HubWingetError }
    try {
        Invoke-HubWingetInstaller
        if (-not (Find-HubWinget)) { throw 'winget unavailable after bootstrap.' }
    } catch { $script:HubWingetError = $_.Exception.Message; throw }
}

function Install-HubPackage($id, $source = 'winget') {
    Ensure-HubWinget
    $baseArgs = @('install', '--id', $id, '--exact', '--source', $source, '--silent', '--disable-interactivity', '--accept-package-agreements', '--accept-source-agreements')
    $args = if ($source -eq 'winget') { $baseArgs + @('--scope','user') } else { $baseArgs }
    $exitCode = Invoke-HubProcess 'winget.exe' $args 240
    # -1978335216 (0x8A150010) = APPINSTALLER_CLI_ERROR_NO_APPLICABLE_INSTALLER (ex.: pacote sem escopo user)
    if ($source -eq 'winget' -and $exitCode -eq -1978335216) {
        $exitCode = Invoke-HubProcess 'winget.exe' $baseArgs 240
    }
    # 0 = Sucesso
    # -1978335189 (0x8A15002B) = WINGET_INST_UPDATE_NOT_APPLICABLE (já instalado e atualizado)
    # -1978335187 (0x8A15002D) = WINGET_INST_PACKAGE_ALREADY_INSTALLED (já instalado)
    # -1978335167 (0x8A150041) = WINGET_INST_UPGRADE_NOT_APPLICABLE
    # 3010 / 1641 = Reinicialização necessária / agendada
    $okCodes = @(0, -1978335189, -1978335187, -1978335167, 3010, 1641)
    if ($exitCode -notin $okCodes) { throw "winget $id exit $exitCode" }
}

function Ensure-HubPackage($name, $id, [scriptblock]$detect, $source = 'winget', [scriptblock]$installer) {
    $keys = @{'Claude Code'='claude';'Codex CLI'='codex';'Antigravity CLI'='agy';'OpenCode CLI'='opencode';'Obsidian'='desktop';'Claude Desktop'='desktop';'Antigravity App'='desktop';'Codex App'='desktop'}
    $selected = @($env:IA_HUB_COMPONENTS -split ',' | Where-Object { $_ })
    $force = @($env:IA_HUB_FORCE_COMPONENTS -split ',' | Where-Object { $_ })
    $present = & $detect
    if ($selected.Count -and $keys[$name] -notin $selected) { return [pscustomobject]@{name=$name;state='skipped';detail='Outside selected components'} }
    if ($present -and $keys[$name] -notin $force) { return [pscustomobject]@{name=$name;state='present';detail='Existing installation preserved'} }
    Write-Host "Installing $name ..."
    try {
        if ($installer) { & $installer } else { Install-HubPackage $id $source }
        Update-HubPath
        if (-not (& $detect)) { throw 'Installer completed but application was not found.' }
        Write-Host "OK: $name instalado."
        return [pscustomobject]@{name=$name;state='installed';detail='Authentication may still be required'}
    } catch {
        Update-HubPath
        if (& $detect) {
            return [pscustomobject]@{name=$name;state='present';detail="Existing installation preserved ($($_.Exception.Message))"}
        }
        Write-Host "AVISO: Falha ao instalar $name ($($_.Exception.Message)). Continuando..."
        return [pscustomobject]@{name=$name;state='failed';detail=$_.Exception.Message}
    }
}

function Install-HubNativeScript($url, $name) {
    $dir = if ($env:IA_HUB_WORK_DIR) { $env:IA_HUB_WORK_DIR } else { Join-Path $script:HubRoot '.tools' }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir "$name-install.ps1"
    Invoke-HubDownload $url $file
    $exitCode = Invoke-HubProcess 'powershell.exe' @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $file) 240
    if ($exitCode -ne 0) { throw "$name installer exit $exitCode" }
}

function Install-HubOpenCode {
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'OpenCode bootstrap requires Windows x64.' }
    $dir = if ($env:IA_HUB_WORK_DIR) { $env:IA_HUB_WORK_DIR } else { Join-Path $script:HubRoot '.tools' }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $zip = Join-Path $dir 'opencode.zip'
    Invoke-HubDownload 'https://github.com/anomalyco/opencode/releases/download/v1.18.33/opencode-windows-x64-baseline.zip' $zip 90 3
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne 'D69FCDF88552EACF8BD3140015E629941F284B603A25FA53BB565BD3BECBF59A') { throw 'OpenCode SHA256 mismatch.' }
    $dest = Join-Path $script:HubRoot 'bin'
    New-Item -ItemType Directory -Force $dest | Out-Null
    Expand-Archive -LiteralPath $zip -DestinationPath $dest -Force
    $userPath = [string][Environment]::GetEnvironmentVariable('PATH','User')
    if ($dest -notin ($userPath -split ';')) { [Environment]::SetEnvironmentVariable('PATH', ($userPath.TrimEnd(';') + ';' + $dest), 'User') }
}

function Test-HubAppx([string]$pattern) {
    try { return [bool](Get-AppxPackage $pattern -ErrorAction SilentlyContinue) } catch { return $false }
}

function Invoke-HubBootstrap {
    Update-HubPath
    $null = Ensure-HubUv
    $results = @(
        Ensure-HubPackage 'Claude Code' 'Anthropic.ClaudeCode' { [bool](Get-Command claude -ErrorAction SilentlyContinue) } 'winget' { Install-HubNativeScript 'https://claude.ai/install.ps1' 'claude' }
        Ensure-HubPackage 'Codex CLI' 'OpenAI.Codex' { [bool](Get-Command codex -ErrorAction SilentlyContinue) } 'winget' { Install-HubNativeScript 'https://chatgpt.com/codex/install.ps1' 'codex' }
        Ensure-HubPackage 'Antigravity CLI' '' { [bool](Get-Command agy -ErrorAction SilentlyContinue) } 'winget' { Install-HubNativeScript 'https://antigravity.google/cli/install.ps1' 'antigravity' }
        Ensure-HubPackage 'OpenCode CLI' '' { [bool](Get-Command opencode -ErrorAction SilentlyContinue) } 'winget' { Install-HubOpenCode }
        Ensure-HubPackage 'Obsidian' 'Obsidian.Obsidian' { (Test-Path "$env:LOCALAPPDATA\Programs\Obsidian\Obsidian.exe") -or (Test-Path "$env:LOCALAPPDATA\Obsidian\Obsidian.exe") -or (Test-Path "$env:ProgramFiles\Obsidian\Obsidian.exe") }
        Ensure-HubPackage 'Claude Desktop' 'Anthropic.Claude' { (Test-Path "$env:LOCALAPPDATA\AnthropicClaude\claude.exe") -or (Test-HubAppx 'Claude*') }
        Ensure-HubPackage 'Antigravity App' 'Google.Antigravity' { (Test-Path "$env:LOCALAPPDATA\Programs\Antigravity\Antigravity.exe") -or (Test-Path "$env:LOCALAPPDATA\Programs\Antigravity\antigravity.exe") }
        Ensure-HubPackage 'Codex App' '9PLM9XGG6VKS' { Test-HubAppx '*Codex*' } 'msstore'
    )
    New-Item -ItemType Directory -Force "$script:HubRoot\contexto" | Out-Null
    [IO.File]::WriteAllText("$script:HubRoot\contexto\bootstrap.json", ($results | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    return $results
}

function Get-HubPort {
    if ($env:IA_HUB_PORT) { return [int]$env:IA_HUB_PORT }
    $file = "$script:HubRoot\contexto\.memory\port"
    if (Test-Path -LiteralPath $file) { return [int]([IO.File]::ReadAllText($file).Trim()) }
    return 43127
}

# Um serviço de OUTRA instalação (ex.: hub antigo) nunca bloqueia nem é encerrado: o Python
# (client.preflight) escolhe outra porta para esta instalação. Aqui só se confirma a porta própria.
function Assert-HubServiceOwnership {
    $port = Get-HubPort
    $socket = New-Object Net.Sockets.TcpClient
    try { $connected = $socket.ConnectAsync('127.0.0.1', $port).Wait(1000) -and $socket.Connected } catch { $connected = $false } finally { $socket.Dispose() }
    if (-not $connected) { return }
    $tokenFile = "$script:HubRoot\contexto\.memory\token"
    if (-not (Test-Path -LiteralPath $tokenFile)) { Write-Host "Porta $port em uso por outro serviço; esta instalação usará outra porta."; return }
    try {
        $token = [IO.File]::ReadAllText($tokenFile).Trim()
        $r = Invoke-RestMethod "http://127.0.0.1:$port/rpc" -Method Post -ContentType 'application/json' -Headers @{Authorization="Bearer $token"} -Body '{"action":"health"}' -TimeoutSec 10
        if ([IO.Path]::GetFullPath($r.result.root) -ne [IO.Path]::GetFullPath($script:HubRoot)) { throw 'Different root' }
    } catch {
        Write-Host "Porta $port pertence a outro serviço; esta instalação usará outra porta (o outro serviço não é alterado)."
    }
}

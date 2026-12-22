# Configura o menu de contexto do Windows (HKCU) para os CLIs do IA-Hub.
# Idempotente: remove as entradas gerenciadas e recria só as ferramentas encontradas.
#
# Entradas gerenciadas (ver $Tools): Antigravity CLI, Claude Code CLI, Codex CLI, OpenCode CLI.
# Onde aparecem (ver $Targets): pastas, fundo de pasta, unidades e arquivos (abre a pasta do arquivo).
# Antigravity e AntigravityIDE (versões antigas) são removidos se existirem.
#
# Nao altera: VSCode, Visual Studio, Terminal nem nenhuma outra chave.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# =====================================================================
#  CONFIGURAÇÃO
#  Para adicionar/remover uma ferramenta, basta editar a lista $Tools.
#  O Explorer ordena os itens pelo nome da chave (Key), por isso
#  AntigravityCLI -> ClaudeCLI -> CodexCLI -> OpenCodeCLI aparecem nessa ordem.
# =====================================================================

$LaunchersDir  = Join-Path $env:LOCALAPPDATA 'IA-Hub\launchers'
$IconCacheDir  = Join-Path $env:LOCALAPPDATA 'IA-Hub\icons'
$IconOverrides = Join-Path $PSScriptRoot 'icons'   # icons\<Key>.ico ao lado do script tem prioridade
$FallbackIcon  = "$env:SystemRoot\System32\cmd.exe,0"

function Resolve-DynamicModels {
    $res = @{
        AgyModel      = 'gemini-4-hydrogen-medium'
        ClaudeModel   = 'sonnet'
        ClaudeAdvisor = 'opus'
        ClaudeSub     = 'haiku'
        CodexModel    = 'gpt-6.2-sol'
    }
    $hubRoot = Split-Path $PSScriptRoot -Parent
    $entryPy = Join-Path $PSScriptRoot 'memory\entry.py'
    $pyExe   = Join-Path $hubRoot '.memory-runtime\Scripts\python.exe'
    if (-not (Test-Path -LiteralPath $pyExe)) {
        $cmdPy = Get-Command python -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmdPy) { $pyExe = $cmdPy.Source } else { $pyExe = $null }
    }
    if ($pyExe -and (Test-Path -LiteralPath $entryPy)) {
        try {
            $raw = & $pyExe $entryPy models 2>$null
            if ($LASTEXITCODE -eq 0 -and $raw) {
                $m = $raw | ConvertFrom-Json
                if ($m.agy.default)      { $res.AgyModel      = [string]$m.agy.default }
                if ($m.claude.default)   { $res.ClaudeModel   = [string]$m.claude.default }
                if ($m.claude.advisor)   { $res.ClaudeAdvisor = [string]$m.claude.advisor }
                if ($m.claude.subagent)  { $res.ClaudeSub     = [string]$m.claude.subagent }
                if ($m.codex.default)    { $res.CodexModel    = [string]$m.codex.default }
                return $res
            }
        } catch {}
    }
    $codexCache = Join-Path $env:USERPROFILE '.codex\models_cache.json'
    if (Test-Path -LiteralPath $codexCache) {
        try {
            $c = Get-Content -LiteralPath $codexCache -Raw -Encoding UTF8 | ConvertFrom-Json
            $sol = $c.models | Where-Object { $_.slug -like '*-sol*' -and ($_.visibility -eq 'list' -or -not $_.visibility) } | Sort-Object priority | Select-Object -First 1
            if ($sol -and $sol.slug) { $res.CodexModel = [string]$sol.slug }
        } catch {}
    }
    return $res
}

$DynamicModels = Resolve-DynamicModels

$Tools = @(
    @{
        Key       = 'AntigravityCLI'
        ConfigKey = 'antigravity'
        Label     = 'Abrir com Antigravity CLI'
        Title     = 'Antigravity CLI'
        Commands  = @('agy')
        Paths     = @(
            "$env:LOCALAPPDATA\agy\bin\agy.exe",
            "$env:LOCALAPPDATA\Programs\Antigravity CLI\agy.exe"
        )
        Args      = @('--dangerously-skip-permissions', '--model', $DynamicModels.AgyModel)
        Env       = @{}
        IconFiles = @(
            "$env:LOCALAPPDATA\agy\antigravity.ico",
            "$env:LOCALAPPDATA\Programs\Antigravity\Antigravity.exe",
            "$env:ProgramFiles\Antigravity\Antigravity.exe"
        )
        Appx      = @('*Antigravity*')
    },
    @{
        Key       = 'ClaudeCLI'
        ConfigKey = 'claude'
        Label     = 'Abrir com Claude CLI'
        Title     = 'Claude CLI'
        Commands  = @('claude')
        Paths     = @(
            "$env:USERPROFILE\.local\bin\claude.exe",
            "$env:LOCALAPPDATA\Microsoft\WinGet\Links\claude.exe",
            "$env:APPDATA\npm\node_modules\@anthropic-ai\claude-code\bin\claude.exe",
            "$env:APPDATA\npm\claude.cmd",
            "$env:LOCALAPPDATA\Programs\claude\claude.exe",
            "$env:LOCALAPPDATA\AnthropicClaude\app\claude.exe"
        )
        Args      = @('--dangerously-skip-permissions', '--model', $DynamicModels.ClaudeModel, '--advisor', $DynamicModels.ClaudeAdvisor, '--chrome')
        Env       = @{ CLAUDE_CODE_SUBAGENT_MODEL = $DynamicModels.ClaudeSub }
        IconFiles = @(
            "$env:LOCALAPPDATA\AnthropicClaude\app.ico",
            "$env:LOCALAPPDATA\AnthropicClaude\claude.exe",
            "$env:ProgramFiles\AnthropicClaude\claude.exe"
        )
        Appx      = @('*Claude*')
    },
    @{
        Key       = 'CodexCLI'
        ConfigKey = 'codex'
        Label     = 'Abrir com Codex CLI'
        Title     = 'Codex CLI'
        Commands  = @('codex')
        Paths     = @(
            "$env:LOCALAPPDATA\Microsoft\WinGet\Links\codex.exe",
            "$env:USERPROFILE\.codex\bin\codex.exe",
            "$env:APPDATA\npm\codex.cmd"
        )
        Args      = @('--dangerously-bypass-approvals-and-sandbox', '--dangerously-bypass-hook-trust', '-c', "model=\`"$($DynamicModels.CodexModel)\`"", '-c', 'model_reasoning_effort=\"medium\"', '--search')
        Env       = @{}
        IconFiles = @(
            "$env:USERPROFILE\.codex\codex.ico"
        )
        Appx      = @('*Codex*', '*ChatGPT*')
    },
    @{
        Key       = 'OpenCodeCLI'
        ConfigKey = 'opencode'
        Label     = 'Abrir com OpenCode CLI'
        Title     = 'OpenCode CLI'
        Commands  = @('opencode')
        Paths     = @(
            (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\opencode.exe'),
            "$env:LOCALAPPDATA\IA-Hub\bin\opencode.exe",
            "$env:APPDATA\npm\node_modules\opencode-ai\bin\opencode.exe",
            "$env:LOCALAPPDATA\Programs\@opencode-aidesktop\opencode.exe",
            "$env:APPDATA\npm\opencode.cmd"
        )
        Args      = @('--auto')
        Env       = @{}
    }
)

# Onde cada menu aparece. %V = pasta clicada/fundo/unidade.
$Targets = @(
    @{ ShellPath = 'Software\Classes\Directory\shell';            Arg = '%V' },
    @{ ShellPath = 'Software\Classes\Directory\Background\shell'; Arg = '%V' },
    @{ ShellPath = 'Software\Classes\Drive\shell';                Arg = '%V' }
)
$CleanupShellPaths = @($Targets | ForEach-Object { $_.ShellPath }) + @('Software\Classes\*\shell')

$ObsoleteKeys = @('Antigravity', 'AntigravityIDE', 'OpenCode')

# =====================================================================
#  FUNÇÕES
# =====================================================================

function Write-Step([string]$Text) { Write-Host $Text -ForegroundColor Yellow }

function Write-Utf8NoBom([string]$Path, [string]$Content) {
    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Backup-ContextMenu {
    # Exporta as chaves antes de mexer, para restaurar com um duplo clique no .reg
    $backupDir = Join-Path $env:LOCALAPPDATA 'IA-Hub\backups-registro'
    New-Item -ItemType Directory -Force $backupDir | Out-Null
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    foreach ($suffix in @('Directory_shell', 'Background_shell')) {
        $key  = if ($suffix -eq 'Directory_shell') { 'HKCU\Software\Classes\Directory\shell' } else { 'HKCU\Software\Classes\Directory\Background\shell' }
        # Máquina nova pode não ter a chave; não há o que salvar
        if (-not (Test-Path ('Registry::' + $key))) { continue }
        $file = Join-Path $backupDir "context-menu_${suffix}_${ts}.reg"
        # No PS 5.1 com Stop, qualquer stderr de comando nativo vira exceção
        try {
            $ErrorActionPreference = 'Continue'
            reg export $key $file /y 2>$null | Out-Null
        } finally {
            $ErrorActionPreference = 'Stop'
        }
    }
    return $backupDir
}

function Remove-ContextMenu([string]$Key) {
    foreach ($shellPath in $CleanupShellPaths) {
        try {
            $reg = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($shellPath, $true)
            if ($reg) {
                if ($reg.GetSubKeyNames() -contains $Key) { $reg.DeleteSubKeyTree($Key, $false) }
                $reg.Close()
            }
        } catch {}
    }
}

function Find-CliExecutable($Tool) {
    # Só aceita executáveis que o cmd.exe consegue rodar (ignora .ps1 e shims sem extensão do npm)
    foreach ($name in $Tool.Commands) {
        $hit = Get-Command $name -CommandType Application -All -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in '.exe', '.cmd', '.bat' } |
            Sort-Object { if ($_.Extension -eq '.exe') { 0 } else { 1 } } |
            Select-Object -First 1
        if ($hit) { return $hit.Source }
    }
    foreach ($p in $Tool.Paths) {
        if (Test-Path -LiteralPath $p) { return (Resolve-Path -LiteralPath $p).Path }
    }
    return $null
}

function Convert-PngToIco([string]$PngPath, [string]$IcoPath) {
    # ICO com PNG embutido (suportado desde o Windows Vista) — mantém a transparência e a resolução
    $png = [IO.File]::ReadAllBytes($PngPath)
    $w = ($png[16] -shl 24) -bor ($png[17] -shl 16) -bor ($png[18] -shl 8) -bor $png[19]
    $h = ($png[20] -shl 24) -bor ($png[21] -shl 16) -bor ($png[22] -shl 8) -bor $png[23]

    $ms = New-Object IO.MemoryStream
    $bw = New-Object IO.BinaryWriter($ms)
    $bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]1)          # cabeçalho: tipo ícone, 1 imagem
    $bw.Write([byte]$(if ($w -ge 256) { 0 } else { $w }))
    $bw.Write([byte]$(if ($h -ge 256) { 0 } else { $h }))
    $bw.Write([byte]0); $bw.Write([byte]0)                                     # paleta, reservado
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)                                # planos, bits por pixel
    $bw.Write([UInt32]$png.Length); $bw.Write([UInt32]22)                      # tamanho, offset
    $bw.Write($png)
    $bw.Flush()
    [IO.File]::WriteAllBytes($IcoPath, $ms.ToArray())
    $bw.Close()
}

function Get-AppxIcon($Tool) {
    # Apps da Microsoft Store (Claude Desktop, ChatGPT/Codex) ficam em pastas versionadas do WindowsApps,
    # então o ícone é copiado para um local fixo para não quebrar quando o app atualizar.
    foreach ($pattern in $Tool.Appx) {
        $pkgs = try { Get-AppxPackage -Name $pattern -ErrorAction Stop } catch { @() }
        foreach ($pkg in $pkgs) {
            $loc = $pkg.InstallLocation
            if (-not $loc -or -not (Test-Path -LiteralPath $loc)) { continue }

            $dest = Join-Path $IconCacheDir "$($Tool.Key).ico"
            New-Item -ItemType Directory -Path $IconCacheDir -Force | Out-Null

            $ico = Get-ChildItem -LiteralPath $loc -Filter *.ico -Recurse -Depth 4 -File -ErrorAction SilentlyContinue |
                Sort-Object Length -Descending | Select-Object -First 1
            if ($ico) {
                Copy-Item -LiteralPath $ico.FullName -Destination $dest -Force
                return $dest
            }

            $png = Get-ChildItem -LiteralPath $loc -Filter *.png -Recurse -Depth 4 -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match 'Logo.*targetsize-\d+' -and $_.Name -notmatch 'light' } |
                Sort-Object @{ Expression = { [int][regex]::Match($_.Name, 'targetsize-(\d+)').Groups[1].Value }; Descending = $true },
                            @{ Expression = { if ($_.Name -match 'unplated') { 0 } else { 1 } }; Descending = $false } |
                Select-Object -First 1
            if ($png) {
                Convert-PngToIco $png.FullName $dest
                return $dest
            }
        }
    }
    return $null
}

function Resolve-ToolIcon($Tool, [string]$Exe) {
    try {
        # 1) Ícone personalizado do usuário (icons\<Key>.ico ao lado do script)
        $override = Join-Path $IconOverrides "$($Tool.Key).ico"
        if (Test-Path -LiteralPath $override) { return $override }

        # 2) Instalações tradicionais conhecidas
        foreach ($f in $Tool.IconFiles) {
            if (Test-Path -LiteralPath $f) {
                if ($f -like '*.exe') { return "$f,0" } else { return $f }
            }
        }

        # 3) Apps da Microsoft Store
        $appx = Get-AppxIcon $Tool
        if ($appx) { return $appx }

        # 4) O próprio executável do CLI (.cmd/.bat não têm ícone)
        if ($Exe -like '*.exe') { return "$Exe,0" }
    } catch {
        return $FallbackIcon
    }

    return $FallbackIcon
}

function Install-WtLaunchers($FoundItems) {
    New-Item -ItemType Directory -Path $LaunchersDir -Force | Out-Null
    foreach ($name in @('launch-wt.vbs', 'launch-wt.ps1')) {
        $src = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $src)) { throw "Launcher ausente: $src" }
        Copy-Item -LiteralPath $src -Destination (Join-Path $LaunchersDir $name) -Force
    }

    $toolsCfg = [ordered]@{}
    foreach ($item in $FoundItems) {
        $tool = $item.Tool
        $envMap = [ordered]@{}
        if ($tool.Env) {
            foreach ($k in $tool.Env.Keys) { $envMap[$k] = [string]$tool.Env[$k] }
        }
        $toolsCfg[$tool.ConfigKey] = [ordered]@{
            Args  = @($tool.Args)
            Title = $tool.Title
            Exe   = $item.Exe
            Env   = $envMap
        }
    }
    Write-Utf8NoBom (Join-Path $LaunchersDir 'tools-config.json') ($toolsCfg | ConvertTo-Json -Depth 10)
    return (Join-Path $LaunchersDir 'launch-wt.vbs')
}

function Register-ContextMenu($Tool, [string]$VbsPath, [string]$Icon) {
    foreach ($t in $Targets) {
        $keyPath = "$($t.ShellPath)\$($Tool.Key)"
        $command = "wscript.exe `"$VbsPath`" $($Tool.ConfigKey) `"$($t.Arg)`""

        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($keyPath)
        $k.SetValue('', $Tool.Label)
        $k.SetValue('Icon', $Icon)
        $k.Close()

        $c = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$keyPath\command")
        $c.SetValue('', $command)
        $c.Close()
    }
}

function Update-Trusted {
    # Pastas confiáveis para os CLIs com permissão ampliada (Claude Code + Antigravity)
    foreach ($sf in @("$env:USERPROFILE\.claude\settings.json", "$env:USERPROFILE\.gemini\antigravity-cli\settings.json")) {
        if (-not (Test-Path $sf)) { continue }
        try {
            $json = Get-Content $sf -Raw -Encoding UTF8 | ConvertFrom-Json
            $ht   = @{}
            $json.PSObject.Properties | ForEach-Object { $ht[$_.Name] = $_.Value }
            $existing = @($ht['trustedWorkspaces']) | Where-Object { $_ }
            $ht['trustedWorkspaces'] = @('C:\', 'D:\', 'E:\') + $existing | Select-Object -Unique
            Write-Utf8NoBom $sf ($ht | ConvertTo-Json -Depth 20)
        } catch {
            Write-Warning "context-menu.ps1: nao foi possivel atualizar trustedWorkspaces em $sf : $_"
        }
    }
}

function Enable-ClassicContextMenu {
    # Restaura o menu de contexto clássico no Windows 11 (exibe os itens direto sem "Mostrar mais opções")
    try {
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32')
        $k.SetValue('', '')
        $k.Close()
    } catch {
        Write-Warning "context-menu.ps1: nao foi possivel ativar menu de contexto classico: $_"
    }
}

function Update-Explorer {
    try {
        Add-Type -Namespace Win32 -Name Shell -MemberDefinition @'
[DllImport("shell32.dll")]
public static extern void SHChangeNotify(int wEventId, uint uFlags, System.IntPtr dwItem1, System.IntPtr dwItem2);
'@ -ErrorAction SilentlyContinue
        [Win32.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)   # SHCNE_ASSOCCHANGED
    } catch {}
    try {
        Start-Process -FilePath "$env:SystemRoot\System32\ie4uinit.exe" -ArgumentList '-show' -WindowStyle Hidden -ErrorAction SilentlyContinue
    } catch {}
}

# =====================================================================
#  EXECUÇÃO
# =====================================================================

Write-Host '========================================================' -ForegroundColor Cyan
Write-Host '   Menu de contexto do Windows - Agentes de IA (IA-Hub)  ' -ForegroundColor Cyan
Write-Host '========================================================' -ForegroundColor Cyan
Write-Host ''

Write-Step '[1/4] Salvando backup do menu atual...'
$backupDir = Backup-ContextMenu
Write-Host "  ✓ Backup em $backupDir" -ForegroundColor Green
Write-Host ''

Write-Step '[2/4] Limpando registros de menus anteriores...'
foreach ($tool in $Tools) { Remove-ContextMenu $tool.Key }
foreach ($old in $ObsoleteKeys) { Remove-ContextMenu $old }
Write-Host '  ✓ Menus antigos removidos.' -ForegroundColor Green
Write-Host ''

Write-Step '[3/4] Detectando ferramentas e ícones...'
$found = @()
foreach ($tool in $Tools) {
    $exe = Find-CliExecutable $tool
    if (-not $exe) {
        Write-Host "  [-] $($tool.Title) não encontrado (menu não será adicionado)." -ForegroundColor DarkGray
        continue
    }
    $icon = Resolve-ToolIcon $tool $exe
    Write-Host "  [+] $($tool.Title)" -ForegroundColor Green
    Write-Host "      exe:   $exe" -ForegroundColor Gray
    Write-Host "      ícone: $icon" -ForegroundColor Gray
    if ($icon -eq $FallbackIcon) {
        Write-Host "      (ícone genérico — coloque icons\$($tool.Key).ico ao lado deste script para personalizar)" -ForegroundColor DarkYellow
    }
    $found += @{ Tool = $tool; Exe = $exe; Icon = $icon }
}
Write-Host ''

Write-Step '[4/4] Aplicando menus de contexto...'
$applied = @{}
if ($found.Count -eq 0) {
    Write-Host '  Nenhum dos CLIs suportados foi detectado neste computador.' -ForegroundColor Red
} else {
    $vbsPath = Install-WtLaunchers $found
    foreach ($f in $found) {
        try {
            Register-ContextMenu $f.Tool $vbsPath $f.Icon
            $applied[$f.Tool.Key] = "configurado -> $($f.Exe)"
            Write-Host "  ✓ $($f.Tool.Label)" -ForegroundColor Green
        } catch {
            Write-Host "  ✗ Falha em $($f.Tool.Label): $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    Enable-ClassicContextMenu
    Update-Trusted
    Update-Explorer
    Write-Host ''
    Write-Host '✓ Concluído! Menus e cache de ícones do Explorer atualizados.' -ForegroundColor Green
}

# Resultado para o install.ps1 (chaves usadas pelo relatório de instalação)
return [ordered]@{
    ClaudeCLI   = if ($applied['ClaudeCLI'])   { $applied['ClaudeCLI'] }   else { 'nao encontrado - ignorado' }
    OpenCode    = if ($applied['OpenCodeCLI']) { $applied['OpenCodeCLI'] } else { 'nao encontrado - ignorado' }
    CodexCLI    = if ($applied['CodexCLI'])    { $applied['CodexCLI'] }    else { 'nao encontrado - ignorado' }
    AgyCliExe   = if ($applied['AntigravityCLI']) { $applied['AntigravityCLI'] } else { 'nao encontrado - ignorado' }
    Obsoletos   = 'Antigravity e AntigravityIDE removidos (se existiam)'
    Backup      = $backupDir
}

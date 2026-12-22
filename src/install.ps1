# Instala clientes ausentes, dependências e memória compartilhada neste PC.
# Uso (depois do git clone, em qualquer pasta):
#   powershell -ExecutionPolicy Bypass -File <pasta-do-hub>\install.ps1
# Pode rodar de novo sem problema (idempotente). Faz backup antes de alterar.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$hub   = $PSScriptRoot
$H     = $env:USERPROFILE
$utf8  = New-Object System.Text.UTF8Encoding($false)
$bk    = Join-Path $hub ("_backup\{0}-{1}" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd_HHmm'))
$res   = [ordered]@{}
. "$hub\scripts\bootstrap.ps1"
Assert-HubServiceOwnership
& "$hub\scripts\install-memory.ps1" -RuntimeOnly
Write-HubEvent 'clients' 'running'
$components = @(Invoke-HubBootstrap)
Write-HubEvent 'clients' 'done'
Write-HubEvent 'config' 'running'
foreach ($component in $components) { $res[$component.name] = "$($component.state): $($component.detail)" }

function Backup($p) {
    if (-not (Test-Path $p)) { return }
    $rel = $p.Replace($H, 'HOME').Replace($env:APPDATA, 'APPDATA') -replace ':', ''
    $d = Join-Path $bk $rel
    New-Item -ItemType Directory -Force (Split-Path $d) | Out-Null
    Copy-Item $p $d -Recurse -Force
}
function Tem($dirs, $cmd) {
    foreach ($d in $dirs) { if (Test-Path $d) { return $true } }
    return [bool]($cmd -and (Get-Command $cmd -ErrorAction SilentlyContinue))
}
function Gravar($p, $txt) { New-Item -ItemType Directory -Force (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, $txt, $utf8) }

# ---------- Claude Code ----------
if (Tem @("$H\.claude", "$env:LOCALAPPDATA\AnthropicClaude", "$env:APPDATA\Claude") 'claude') {
    $f = "$H\.claude\settings.json"
    Backup $f; Backup "$H\.claude\CLAUDE.md"; Backup "$H\.claude\agents"
    $raw = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 } else { '' }
    $s = $null
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try { $s = $raw | ConvertFrom-Json } catch { Write-Warning "Claude settings.json invalido; backup salvo em $bk" }
    }
    if ($null -eq $s) { $s = New-Object psobject }
    $padrao = [ordered]@{ language = 'portugues brasil'; model = 'sonnet'; advisorModel = 'opus'; autoCompactEnabled = $true }
    foreach ($k in $padrao.Keys) { $s | Add-Member -NotePropertyName $k -NotePropertyValue $padrao[$k] -Force }
    Gravar $f ($s | ConvertTo-Json -Depth 20)
    $res['Claude Code'] = 'configurado (Sonnet, advisor Opus, auto-compact, subagentes)'
} else { $res['Claude Code'] = 'não instalado - ignorado' }

# ---------- Codex (ChatGPT) ----------
if (Tem @("$H\.codex", "$env:LOCALAPPDATA\OpenAI\Codex") 'codex') {
    Backup "$H\.codex\AGENTS.md"
    # Perfis e migração por versão pertencem ao instalador Python da memória,
    # executado abaixo; preservar modelo, permissões e configurações do usuário.
    $res['Codex'] = 'detectado (perfis delegados ao instalador Python)'
} else { $res['Codex'] = 'não instalado - ignorado' }

# ---------- Antigravity / Gemini ----------
if (Tem @("$H\.gemini", "$env:LOCALAPPDATA\Programs\Antigravity") 'agy') {
    New-Item -ItemType Directory -Force "$H\.gemini" | Out-Null
    Backup "$H\.gemini\GEMINI.md"; Backup "$H\.gemini\config\rules"
    $res['Antigravity'] = 'configurado (GEMINI.md do hub, regras existentes preservadas)'
} else { $res['Antigravity'] = 'não instalado - ignorado' }

# ---------- OpenCode (somente memória; sem orquestração) ----------
if (Tem @("$H\.config\opencode") 'opencode') {
    $o = "$H\.config\opencode"
    Backup "$o\opencode.jsonc"
    $cfg = [IO.File]::ReadAllText("$hub\opencode\opencode.jsonc", $utf8)
    $inst = ("$o\ia-hub.md").Replace('\', '/')
    $cfg = [regex]::Replace($cfg, '"instructions"\s*:\s*\[[^\]]*\]', "`"instructions`": [`"$inst`"]")
    if (-not (Test-Path "$o\opencode.jsonc") -and -not (Test-Path "$o\opencode.json")) { Gravar "$o\opencode.jsonc" $cfg }
    # Agentes/AGENTS.md do hub antigo são removidos por memory\install.py (só os de hash conhecido).
    $res['OpenCode'] = 'configurado (somente memória compartilhada)'
} else { $res['OpenCode'] = 'não instalado - ignorado' }

# ---------- Menu de contexto do Windows ----------
if ($IsWindows -or $env:OS -eq 'Windows_NT') {
    try {
        $ctxResult = & "$hub\scripts\context-menu.ps1"
        $res['Menu contexto (ClaudeCLI)'] = $ctxResult['ClaudeCLI']
        $res['Menu contexto (OpenCode)']  = $ctxResult['OpenCode']
    } catch {
        $res['Menu contexto'] = "aviso: $($_.Exception.Message)"
        Write-Host "AVISO: Menu de contexto nao configurado ($($_.Exception.Message)). Continuando..."
    }
} else { $res['Menu contexto'] = 'ignorado (não é Windows)' }

# ---------- Obsidian ----------
$obsExe = "$env:LOCALAPPDATA\Programs\Obsidian\Obsidian.exe"
if (-not (Test-Path $obsExe)) { $obsExe = "$env:LOCALAPPDATA\Obsidian\Obsidian.exe" }
if (-not (Test-Path $obsExe)) { $obsExe = "$env:ProgramFiles\Obsidian\Obsidian.exe" }
if (Test-Path $obsExe) {
    try {
        $f = "$env:APPDATA\obsidian\obsidian.json"
        $rawObs = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 } else { '' }
        $j = if (-not [string]::IsNullOrWhiteSpace($rawObs)) { $rawObs | ConvertFrom-Json } else { [pscustomobject]@{ vaults = New-Object psobject } }
        if (-not $j.vaults) { $j | Add-Member vaults (New-Object psobject) -Force }
        $existe = $j.vaults.PSObject.Properties | Where-Object { $_.Value.path -eq $hub }
        $outrosCofres = @($j.vaults.PSObject.Properties | Where-Object { $_.Value.path -ne $hub }).Count
        if (-not $existe -and -not (Get-Process Obsidian -ErrorAction SilentlyContinue)) {  # com o app aberto ele sobrescreve o arquivo; sync.ps1 registra depois
            $j.vaults | Add-Member -NotePropertyName (-join ((1..16) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })) -NotePropertyValue ([pscustomobject]@{ path = $hub; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); open = $true })
            Gravar $f ($j | ConvertTo-Json -Depth 10)
        }
        if ($outrosCofres -gt 0) {
            # O usuário já tem cofres: nada do atalho/abertura padrão é alterado. O hub só é adicionado à lista.
            $res['Obsidian'] = "hub adicionado à lista de cofres; atalho e cofres existentes intocados ($hub)"
        } else {
            # Obsidian 1.14+ ignora cofres registrados por fora: o atalho do Iniciar abre o hub direto via obsidian://
            $lnk = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Obsidian.lnk"
            $sh = New-Object -ComObject WScript.Shell
            if (-not (Test-Path $lnk)) { New-Item -ItemType Directory -Force (Split-Path $lnk) | Out-Null; $s = $sh.CreateShortcut($lnk); $s.TargetPath = $obsExe; $s.Save() }
            Backup $lnk
            $s = $sh.CreateShortcut($lnk); $s.Arguments = '"obsidian://open?path=' + [uri]::EscapeDataString($hub) + '"'; $s.Save()
            $res['Obsidian'] = "atalho do Iniciar abre sempre o hub ($hub)"
        }
    } catch {
        $res['Obsidian'] = "instalado (aviso ao configurar cofre/atalho: $($_.Exception.Message))"
    }
} else { $res['Obsidian'] = 'não instalado - o hub funciona sem ele' }

# ---------- Contexto local (perfil e notas de projeto; nunca vai para o git) ----------
New-Item -ItemType Directory -Force "$hub\contexto\projetos" | Out-Null
if (-not (Test-Path "$hub\contexto\perfil.md")) { Copy-Item "$hub\modelos\perfil.md" "$hub\contexto\perfil.md" }
Copy-Item "$hub\modelos\projeto.md" "$hub\contexto\projetos\_modelo.md" -Force
$res['Contexto local'] = "$hub\contexto (preencha perfil.md se quiser)"
# ---------- Tarefa agendada: no login (com fallback para pasta Startup) ----------
try {
    $a  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$hub\scripts\sync.ps1`""
    $t1 = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName 'IA-Hub Sync' -Action $a -Trigger $t1 -Settings $st -Description "Sincroniza regras de IA a partir de $hub" -Force | Out-Null
    $res['Tarefa agendada'] = 'IA-Hub Sync (a cada login)'
} catch {
    try {
        $startupDir = [Environment]::GetFolderPath('Startup')
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut((Join-Path $startupDir 'IA-Hub Sync.lnk'))
        $lnk.TargetPath = (Get-Command powershell.exe).Source
        $lnk.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$hub\scripts\sync.ps1`""
        $lnk.WindowStyle = 7
        $lnk.Save()
        $res['Tarefa agendada'] = 'Pasta Iniciar (tarefa agendada negada)'
    } catch {
        $res['Tarefa agendada'] = 'manual (use sincronizar.cmd quando editar regras)'
    }
}

# ---------- Primeira sincronização ----------
& "$hub\scripts\sync.ps1"
$res['Sync'] = (Get-Content "$hub\scripts\sync.log" -Tail 1)
Write-HubEvent 'config' 'done'
& "$hub\scripts\install-memory.ps1" -SkipRuntime
$res['Memória compartilhada'] = 'serviço local, MCPs, captura, busca semântica e tarefa no login'

Write-Host "`nConfiguracao do IA-Hub em $hub`n"
$res.GetEnumerator() | ForEach-Object { Write-Host ("  {0,-16} {1}" -f $_.Key, $_.Value) }
if (Test-Path $bk) { Write-Host "`n  Backup: $bk" }
Write-Host "`n  ChatGPT (app/web): cole o texto de chatgpt\instrucoes-personalizadas.md em Configurações > Personalização."
Write-Host '  Entre nas contas dos aplicativos e reabra as sessoes existentes. Logins e captura em apps graficos nao foram validados pelo instalador.'
$failed = @($components | Where-Object state -eq 'failed')
$optionalDesktop = @('Obsidian', 'Claude Desktop', 'Antigravity App', 'Codex App')
$criticalFailed = @($failed | Where-Object { $_.name -notin $optionalDesktop })
if ($criticalFailed.Count) {
    Write-Warning "Instalacao parcial (componentes criticos pendentes: $($criticalFailed.name -join ', ')). Veja contexto\bootstrap.json."
    Write-HubEvent 'complete' 'partial'
    exit 2
}
if ($failed.Count) {
    Write-Warning "Apps opcionais pendentes: $($failed.name -join ', '). Nucleo e memoria prontos; veja contexto\bootstrap.json."
    Write-HubEvent 'complete' 'partial'
    exit 2
}
Write-Host '  Instalacao e verificacao da memoria concluidas. Relatorios: contexto\bootstrap.json e contexto\.memory\doctor.json.'
Write-HubEvent 'complete' 'ok'

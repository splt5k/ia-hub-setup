param(
    [Parameter(Mandatory = $true)]
    [string]$Tool,
    [string]$Target = ''
)

$ErrorActionPreference = 'Stop'

$dir = $HOME
if (-not [string]::IsNullOrWhiteSpace($Target)) {
    $clean = $Target.Trim('"')
    if (Test-Path -LiteralPath $clean -PathType Container) {
        $dir = (Resolve-Path -LiteralPath $clean).Path
    } elseif (Test-Path -LiteralPath $clean -PathType Leaf) {
        $dir = Split-Path -Path (Resolve-Path -LiteralPath $clean).Path -Parent
    }
}

$cfgPath = Join-Path $PSScriptRoot 'tools-config.json'
$allCfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$cfg = $allCfg.$Tool
if (-not $cfg) { throw "Ferramenta nao configurada: $Tool" }

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('$Host.UI.RawUI.WindowTitle = ' + "'" + $cfg.Title.Replace("'", "''") + "'")
$lines.Add('Set-Location -LiteralPath ' + "'" + $dir.Replace("'", "''") + "'")

if ($cfg.Env) {
    foreach ($prop in $cfg.Env.PSObject.Properties) {
        $lines.Add('$env:' + $prop.Name + ' = ' + "'" + ([string]$prop.Value).Replace("'", "''") + "'")
    }
}

$quotedArgs = @()
if ($cfg.Args) {
    $quotedArgs = @($cfg.Args | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" })
}
$argStr = $quotedArgs -join ' '
$lines.Add('& ' + "'" + ([string]$cfg.Exe).Replace("'", "''") + "' " + $argStr)

$scriptText = $lines -join "`n"
$encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($scriptText))

$wtCmd = Get-Command 'wt.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($wtCmd) {
    $profileArg = 'Windows PowerShell'
    $wtSettingsCandidates = @(
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json",
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json",
        "$env:LOCALAPPDATA\Microsoft\Windows Terminal\settings.json"
    )
    foreach ($sPath in $wtSettingsCandidates) {
        if (Test-Path -LiteralPath $sPath) {
            try {
                $wtJson = Get-Content -LiteralPath $sPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $psProfile = $wtJson.profiles.list | Where-Object { $_.name -eq 'Windows PowerShell' -or $_.name -eq 'PowerShell' } | Select-Object -First 1
                if ($psProfile -and $psProfile.guid) {
                    $profileArg = $psProfile.guid
                    break
                } elseif ($wtJson.defaultProfile) {
                    $profileArg = $wtJson.defaultProfile
                    break
                }
            } catch {}
        }
    }
    $wtDir = if ($dir.EndsWith('\')) { "$dir." } else { $dir }
    $wtArgs = '-p "' + $profileArg + '" -d "' + $wtDir + '" -- powershell.exe -NoExit -EncodedCommand ' + $encoded
    Start-Process -FilePath $wtCmd.Source -ArgumentList $wtArgs
} else {
    Start-Process -FilePath 'powershell.exe' -WorkingDirectory $dir -ArgumentList @('-NoExit', '-EncodedCommand', $encoded)
}

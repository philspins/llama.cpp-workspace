<#
.SYNOPSIS
  Switch Claude Code in a repo between live Claude (Anthropic) and the local llama.cpp model.

.DESCRIPTION
  'local'  adds the local-model env keys to <Repo>\.claude\settings.local.json (merging with
           anything already in that file) and keeps that file out of git via .git\info\exclude.
  'claude' removes exactly those keys again; deletes the file if nothing else is left in it.
  'status' shows which one the repo is set to and whether the local server is up.

  Takes effect for NEW Claude Code sessions: in VS Code start a new Claude conversation
  (or Developer: Reload Window); in a terminal, start `claude` again.

.EXAMPLE
  .\use-model.ps1 local  -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 claude -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 status -Repo 'C:\path\to\other-repo'
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('local', 'claude', 'status')][string]$Use,
    [string]$Repo = (Get-Location).Path,
    [string]$BaseUrl = 'http://127.0.0.1:8080'
)
$ErrorActionPreference = 'Stop'

$localEnv = [ordered]@{
    ANTHROPIC_BASE_URL                       = $BaseUrl
    ANTHROPIC_AUTH_TOKEN                     = 'local'
    ANTHROPIC_MODEL                          = 'local'
    ANTHROPIC_DEFAULT_HAIKU_MODEL            = 'local'
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = '1'
    # Keep the tool list identical between requests. With tool search on, Claude Code adds/removes a
    # DeferredToolPlaceholder tool, which changes the prompt before the first user message, so
    # llama-server (hybrid model, checkpoints only from user messages on) re-reads the whole prompt.
    ENABLE_TOOL_SEARCH                       = 'false'
}
# Env keys from earlier versions of this script; removed on every switch.
$legacyEnv = @('ENABLE_CLAUDEAI_MCP_SERVERS')

# Top-level settings for local mode. claude.ai connectors (MCP) connect in the background and appear
# in the tool list from the second request on, which has the same cache-busting effect, so local
# sessions don't load them. (The ENABLE_CLAUDEAI_MCP_SERVERS env var did not work from a project
# settings file; this setting does.) NOTE: 'claude' removes this key even if you had set it yourself.
$localTop = [ordered]@{ disableClaudeAiConnectors = $true }

$Repo = (Resolve-Path -LiteralPath $Repo).Path
$claudeDir = Join-Path $Repo '.claude'
$settingsPath = Join-Path $claudeDir 'settings.local.json'

function Read-Settings {
    if (Test-Path -LiteralPath $settingsPath) {
        $text = [IO.File]::ReadAllText($settingsPath)
        if ($text.Trim()) { return $text | ConvertFrom-Json }
    }
    return [pscustomobject]@{}
}

function Write-Settings($obj) {
    if (-not (Test-Path -LiteralPath $claudeDir)) { New-Item -ItemType Directory -Path $claudeDir | Out-Null }
    $json = $obj | ConvertTo-Json -Depth 32
    [IO.File]::WriteAllText($settingsPath, $json + "`n", (New-Object Text.UTF8Encoding $false))   # UTF-8, no BOM
}

function Test-ServerUp {
    try { (Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "$BaseUrl/health").StatusCode -eq 200 } catch { $false }
}

# Keep settings.local.json out of git without touching the repo's tracked .gitignore.
function Add-GitExclude {
    $gitDir = Join-Path $Repo '.git'
    if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) { return }
    $exclude = Join-Path $gitDir 'info\exclude'
    if (-not (Test-Path -LiteralPath (Split-Path $exclude))) { New-Item -ItemType Directory -Path (Split-Path $exclude) | Out-Null }
    $line = '/.claude/settings.local.json'
    $existing = if (Test-Path -LiteralPath $exclude) { Get-Content -LiteralPath $exclude } else { @() }
    if ($existing -notcontains $line) { Add-Content -LiteralPath $exclude -Value $line }
}

$settings = Read-Settings
$current = if ($settings.PSObject.Properties['env'] -and $settings.env.PSObject.Properties['ANTHROPIC_BASE_URL']) { 'local' } else { 'claude' }

switch ($Use) {
    'status' {
        Write-Host "Repo:   $Repo"
        Write-Host "Model:  $current$(if ($current -eq 'local') { " ($($settings.env.ANTHROPIC_BASE_URL))" })"
        Write-Host "Server: $(if (Test-ServerUp) { "up at $BaseUrl" } else { "not running at $BaseUrl" })"
    }
    'local' {
        if (-not $settings.PSObject.Properties['env']) { $settings | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{}) }
        foreach ($k in $localEnv.Keys) {
            if ($settings.env.PSObject.Properties[$k]) { $settings.env.$k = $localEnv[$k] }
            else { $settings.env | Add-Member -NotePropertyName $k -NotePropertyValue $localEnv[$k] }
        }
        foreach ($k in $legacyEnv) { $settings.env.PSObject.Properties.Remove($k) }
        foreach ($k in $localTop.Keys) {
            if ($settings.PSObject.Properties[$k]) { $settings.$k = $localTop[$k] }
            else { $settings | Add-Member -NotePropertyName $k -NotePropertyValue $localTop[$k] }
        }
        Write-Settings $settings
        Add-GitExclude
        Write-Host "Switched to LOCAL model for new Claude Code sessions in: $Repo"
        if (-not (Test-ServerUp)) {
            Write-Warning "No server at $BaseUrl yet. Start one: $(Join-Path $PSScriptRoot 'start-local-model.ps1')"
        }
    }
    'claude' {
        if ($settings.PSObject.Properties['env']) {
            foreach ($k in @($localEnv.Keys) + $legacyEnv) { $settings.env.PSObject.Properties.Remove($k) }
            if (-not $settings.env.PSObject.Properties.Name) { $settings.PSObject.Properties.Remove('env') }
        }
        foreach ($k in $localTop.Keys) { $settings.PSObject.Properties.Remove($k) }
        if ($settings.PSObject.Properties.Name) { Write-Settings $settings }
        elseif (Test-Path -LiteralPath $settingsPath) { Remove-Item -LiteralPath $settingsPath }
        Write-Host "Switched to live CLAUDE for new Claude Code sessions in: $Repo"
    }
}
if ($Use -ne 'status') { Write-Host 'Start a NEW Claude conversation (or reload the VS Code window) for this to take effect.' }

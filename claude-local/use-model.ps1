<#
.SYNOPSIS
  Switch Claude Code in a repo between live Claude (Anthropic), the local llama.cpp model, and a
  llama.cpp server running on another computer on your network.

.DESCRIPTION
  'local'  adds the local-model env keys to <Repo>\.claude\settings.local.json (merging with
           anything already in that file) and keeps that file out of git via .git\info\exclude.
  'remote' [address]  the same, but pointed at a llama-server on another computer. The address is an
           IP address or host name, optionally with a port (192.168.1.50 or 192.168.1.50:9000);
           it defaults to dark-quasar.local, and the port is 8080 unless you give one here or
           with -Port. That server must listen on the
           network, not just on localhost (--host 0.0.0.0, e.g. nvidia\launch-qwen.ps1 -ListenHost
           0.0.0.0), and its firewall must allow the port. llama-server has no password unless it
           was started with --api-key, so anyone on that network can use it.
  'claude' removes exactly those keys again; deletes the file if nothing else is left in it.
  'status' shows which one the repo is set to and whether that server answers.

  Takes effect for NEW Claude Code sessions: in VS Code start a new Claude conversation
  (or Developer: Reload Window); in a terminal, start `claude` again.

.EXAMPLE
  .\use-model.ps1 local  -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote 192.168.1.50 -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote 192.168.1.50:9000 -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 claude -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 status -Repo 'C:\path\to\other-repo'
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('local', 'remote', 'claude', 'status')][string]$Use,
    [Parameter(Position = 1)][string]$Address,   # only for 'remote': IP address or host name, optionally :port (default dark-quasar.local)
    [string]$Repo = (Get-Location).Path,
    [string]$BaseUrl = 'http://127.0.0.1:8080',  # 'local' only; 'remote' builds its own from -Address
    [ValidateRange(1, 65535)][int]$Port = 8080   # 'remote' only, when -Address has no :port
)
$ErrorActionPreference = 'Stop'

$DefaultRemote = 'dark-quasar.local'   # used by 'remote' when no address is given

if ($Use -eq 'remote') {
    if (-not $Address) { $Address = $DefaultRemote }
    $m = [regex]::Match($Address, '^(?<host>[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?)(:(?<port>\d{1,5}))?$')
    if (-not $m.Success) { throw "'$Address' is not an IP address or host name (optionally followed by :port)." }
    $remotePort = if ($m.Groups['port'].Success) { [int]$m.Groups['port'].Value } else { $Port }
    if ($remotePort -lt 1 -or $remotePort -gt 65535) { throw "Port $remotePort is out of range (1-65535)." }
    $BaseUrl = "http://$($m.Groups['host'].Value):$remotePort"
} elseif ($Address -and -not $PSBoundParameters.ContainsKey('Repo') -and (Test-Path -LiteralPath $Address -PathType Container)) {
    # `use-model.ps1 claude C:\some\repo`: the second positional argument is the repo, not an address.
    $Repo = $Address
    $Address = $null
} elseif ($Address) {
    throw "An address only applies to 'remote'."
}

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

function Test-ServerUp([string]$Url) {
    $uri = [uri]$Url
    # A host name can resolve to IPv6 addresses first, and llama-server listens on IPv4 only (--host 0.0.0.0),
    # so try each IPv4 address on its own as well.
    $targets = @($Url)
    try {
        $targets += [Net.Dns]::GetHostAddresses($uri.Host) | Where-Object AddressFamily -eq 'InterNetwork' |
            ForEach-Object { "$($uri.Scheme)://$($_):$($uri.Port)" }
    } catch { }
    foreach ($t in $targets) {
        try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "$t/health").StatusCode -eq 200) { return $true } } catch { }
    }
    return $false
}

# claude = no custom server configured; local = loopback address; remote = anything else.
function Get-Mode($url) {
    if (-not $url) { return 'claude' }
    $u = $null
    if ([uri]::TryCreate($url, [UriKind]::Absolute, [ref]$u) -and $u.IsLoopback) { return 'local' }
    return 'remote'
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
$configuredUrl = if ($settings.PSObject.Properties['env'] -and $settings.env.PSObject.Properties['ANTHROPIC_BASE_URL']) { $settings.env.ANTHROPIC_BASE_URL } else { $null }
$current = Get-Mode $configuredUrl

switch ($Use) {
    'status' {
        Write-Host "Repo:   $Repo"
        Write-Host "Model:  $current$(if ($configuredUrl) { " ($configuredUrl)" })"
        $checkUrl = if ($configuredUrl) { $configuredUrl } else { $BaseUrl }
        Write-Host "Server: $(if (Test-ServerUp $checkUrl) { "up at $checkUrl" } else { "not running at $checkUrl" })"
    }
    { $_ -in 'local', 'remote' } {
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
        if ($Use -eq 'remote') { Write-Host "Switched to REMOTE model at $BaseUrl for new Claude Code sessions in: $Repo" }
        else { Write-Host "Switched to LOCAL model for new Claude Code sessions in: $Repo" }
        if (-not (Test-ServerUp $BaseUrl)) {
            if ($Use -eq 'remote') {
                Write-Warning ("No server answered at $BaseUrl. On the other computer, start llama-server listening on the network " +
                    "(--host 0.0.0.0, e.g. nvidia\launch-qwen.ps1 -ListenHost 0.0.0.0) and allow port $(([uri]$BaseUrl).Port) through its firewall.")
            } else {
                Write-Warning "No server at $BaseUrl yet. Start one: $(Join-Path $PSScriptRoot 'start-local-model.ps1')"
            }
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

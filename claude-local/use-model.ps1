<#
.SYNOPSIS
  Switch Claude Code in a repo between live Claude (Anthropic), the local llama.cpp model, a
  llama.cpp server running on another computer on your network, Atomic Chat, and Magnitude.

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
  'atomic' [address]  the same, but pointed at Atomic Chat's API (default dark-quasar.local, port 1337).
           Atomic Chat picks the engine by model name, so this asks it which model is loaded and
           uses that name and its context size; if you load another model in the app, run 'atomic'
           again (or give -Model). On another computer the app needs Settings -> Local API Server ->
           Remote access -> Local network, the address you use here in Settings -> Local API Server
           -> Trusted Hosts, and a firewall rule for the port (atomic-chat\atomic-chat.ps1
           enable-remote). Give -ApiKey if you set an API key in the app.
  'magnitude' [address]  the same, but pointed at Magnitude's Anthropic API (default dark-quasar.local,
           port 10100, path /inference/anthropic). Magnitude lists the models in its models folder
           and loads one on the first request (that can take a minute); this uses the only listed
           model, or -Model. Give -ApiKey: Magnitude requires its API key from other computers. It
           accepts IP addresses as they are, but a host name like dark-quasar.local only when it is in
           network.allowedHosts in %USERPROFILE%\.magnitude\config.json on that computer.
  'claude' removes exactly those keys again; deletes the file if nothing else is left in it.
  'status' shows which one the repo is set to and whether that server answers.

  Takes effect for NEW Claude Code sessions: in VS Code start a new Claude conversation
  (or Developer: Reload Window); in a terminal, start `claude` again.

.EXAMPLE
  .\use-model.ps1 local  -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote 192.168.1.50 -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 remote 192.168.1.50:9000 -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 atomic -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 atomic 127.0.0.1 -Repo 'C:\path\to\other-repo'      # Atomic Chat on this computer
  .\use-model.ps1 atomic -ApiKey '<key>' -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 magnitude -ApiKey '<key>' -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 magnitude 192.168.0.24 -ApiKey '<key>' -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 claude -Repo 'C:\path\to\other-repo'
  .\use-model.ps1 status -Repo 'C:\path\to\other-repo'
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('local', 'remote', 'atomic', 'magnitude', 'claude', 'status')][string]$Use,
    [Parameter(Position = 1)][string]$Address,   # only for 'remote'/'atomic'/'magnitude': IP address or host name, optionally :port (default dark-quasar.local)
    [string]$Repo = (Get-Location).Path,
    [string]$BaseUrl = 'http://127.0.0.1:8080',  # 'local' only; the other modes build their own from -Address
    [ValidateRange(1, 65535)][int]$Port = 8080,  # 'remote' only, when -Address has no :port ('atomic' uses 1337 and 'magnitude' 10100 unless you give -Port)
    [string]$Model,                              # 'atomic'/'magnitude' only: model name; default = the only one the server lists
    [string]$ApiKey                              # 'atomic'/'magnitude' only: the server's API key, if it has one
)
$ErrorActionPreference = 'Stop'

$DefaultRemote = 'dark-quasar.local'   # used by 'remote', 'atomic' and 'magnitude' when no address is given

# Servers that pick the engine by model name, and list their models with the context size in OpenAI format.
# Messages: path of the Anthropic API under the server root. Listed: what the model list contains.
$NamedServers = @{
    atomic    = [pscustomobject]@{ Label = 'Atomic Chat'; Port = 1337; Messages = ''; Models = '/v1/models'; Listed = 'loaded'
        Start = 'Start it: atomic-chat\atomic-chat.ps1 launch <host>'; NoModel = 'Load one in the app, or give -Model.' }
    magnitude = [pscustomobject]@{ Label = 'Magnitude'; Port = 10100; Messages = '/inference/anthropic'; Models = '/inference/v1/models'; Listed = 'available'
        Start = 'Start the Magnitude server on that computer.'; NoModel = 'Put one in its models folder, or give -Model.' }
}
$Named = $NamedServers[$Use]   # $null for the llama-server modes

if ($Use -in 'remote', 'atomic', 'magnitude') {
    if (-not $Address) { $Address = $DefaultRemote }
    $m = [regex]::Match($Address, '^(?<host>[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?)(:(?<port>\d{1,5}))?$')
    if (-not $m.Success) { throw "'$Address' is not an IP address or host name (optionally followed by :port)." }
    $defaultPort = if ($Named -and -not $PSBoundParameters.ContainsKey('Port')) { $Named.Port } else { $Port }
    $remotePort = if ($m.Groups['port'].Success) { [int]$m.Groups['port'].Value } else { $defaultPort }
    if ($remotePort -lt 1 -or $remotePort -gt 65535) { throw "Port $remotePort is out of range (1-65535)." }
    $ServerUrl = "http://$($m.Groups['host'].Value):$remotePort"
    $BaseUrl = if ($Named) { $ServerUrl + $Named.Messages } else { $ServerUrl }
} elseif ($Address -and -not $PSBoundParameters.ContainsKey('Repo') -and (Test-Path -LiteralPath $Address -PathType Container)) {
    # `use-model.ps1 claude C:\some\repo`: the second positional argument is the repo, not an address.
    $Repo = $Address
    $Address = $null
} elseif ($Address) {
    throw "An address only applies to 'remote', 'atomic' and 'magnitude'."
}
if (($Model -or $ApiKey) -and -not $Named) { throw "-Model and -ApiKey only apply to 'atomic' and 'magnitude'." }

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
# Env keys only 'atomic' and 'magnitude' set; removed on every switch.
$namedEnv = @('CLAUDE_CODE_MAX_CONTEXT_TOKENS')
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

function Get-FromServer([string]$Url, [string]$Path, [hashtable]$Headers = @{}) {
    $uri = [uri]$Url
    # A host name can resolve to IPv6 addresses first, and llama-server listens on IPv4 only (--host 0.0.0.0),
    # so try each IPv4 address on its own as well. These requests still send the host name in the Host
    # header, as Claude Code does, because Atomic Chat and Magnitude refuse host names they do not trust.
    $targets = @($Url)
    try {
        $targets += [Net.Dns]::GetHostAddresses($uri.Host) | Where-Object AddressFamily -eq 'InterNetwork' |
            ForEach-Object { "$($uri.Scheme)://$($_):$($uri.Port)" }
    } catch { }
    foreach ($t in $targets) {
        $req = [Net.HttpWebRequest]::Create("$t$Path")
        $req.Timeout = 2000
        $req.Host = $uri.Authority
        foreach ($k in $Headers.Keys) { $req.Headers[$k] = $Headers[$k] }
        $resp = $null
        try { $resp = $req.GetResponse() } catch {
            # An HTTP error is an answer too, e.g. a server refusing the host name.
            $we = $_.Exception.InnerException
            if ($we -is [Net.WebException]) { $resp = $we.Response }
        }
        if ($resp) {
            try {
                $body = (New-Object IO.StreamReader $resp.GetResponseStream()).ReadToEnd()
                return [pscustomobject]@{ Status = [int]$resp.StatusCode; Content = $body }
            } finally { $resp.Close() }
        }
    }
    return $null
}

function Test-ServerUp([string]$Url) {
    $r = Get-FromServer $Url '/health'
    return [bool]($r -and $r.Status -eq 200)
}

# Atomic Chat and Magnitude have no llama-server /health; their model list gives the names and context sizes.
# $Url is the server root. Error is $null when the server answered with that list.
function Get-Named($Server, [string]$Url, [string]$Token) {
    $headers = if ($Token -and $Token -ne 'local') { @{ Authorization = "Bearer $Token" } } else { @{} }
    $r = Get-FromServer $Url $Server.Models $headers
    $err = if (-not $r) { "$($Server.Label) did not answer at $Url. $($Server.Start)" }
    elseif ($r.Status -in 403, 421) { "$($Server.Label) at $Url refused the request: $($r.Content -replace [char]0x2192, '->')" }
    elseif ($r.Status -eq 401) { "$($Server.Label) at $Url wants its API key: give -ApiKey." }
    elseif ($r.Status -ne 200) { "$($Server.Label) at $Url answered HTTP $($r.Status)." }
    $models = if ($err) { @() } else { @(($r.Content | ConvertFrom-Json).data | ForEach-Object { [pscustomobject]@{ Id = $_.id; Context = $_.context_length } }) }
    return [pscustomobject]@{ Error = $err; Models = $models }
}

function Format-Listed($listing) { if ($listing.Models) { $listing.Models.Id -join ', ' } else { 'none' } }

# claude = no custom server configured; magnitude = Magnitude's Anthropic path; atomic = a real model name
# (llama-server ignores the name, so the other modes use 'local'); local = loopback address; remote = anything else.
function Get-Mode($url, $model) {
    if (-not $url) { return 'claude' }
    $u = $null
    $isUri = [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$u)
    if ($isUri -and $u.AbsolutePath.TrimEnd('/') -eq $NamedServers.magnitude.Messages) { return 'magnitude' }
    if ($model -and $model -ne 'local') { return 'atomic' }
    if ($isUri -and $u.IsLoopback) { return 'local' }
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
function Get-Env([string]$Name) {
    if ($settings.PSObject.Properties['env'] -and $settings.env.PSObject.Properties[$Name]) { $settings.env.$Name }
}
$configuredUrl = Get-Env 'ANTHROPIC_BASE_URL'
$configuredModel = Get-Env 'ANTHROPIC_MODEL'
$current = Get-Mode $configuredUrl $configuredModel

switch ($Use) {
    'status' {
        Write-Host "Repo:   $Repo"
        Write-Host "Model:  $current$(if ($configuredUrl) { " ($configuredUrl)" })"
        $checkUrl = if ($configuredUrl) { $configuredUrl } else { $BaseUrl }
        $srv = $NamedServers[$current]
        if ($srv) {
            $root = ([uri]$checkUrl).GetLeftPart('Authority')
            Write-Host "Name:   $configuredModel"
            $listing = Get-Named $srv $root (Get-Env 'ANTHROPIC_AUTH_TOKEN')
            if ($listing.Error) { Write-Host "Server: $($listing.Error)" }
            elseif ($listing.Models.Id -contains $configuredModel) { Write-Host "Server: up at $root, model $($srv.Listed)" }
            else { Write-Host "Server: up at $root, but this model is not $($srv.Listed) ($($srv.Listed): $(Format-Listed $listing)). Run '$current' again to switch." }
        } else {
            Write-Host "Server: $(if (Test-ServerUp $checkUrl) { "up at $checkUrl" } else { "not running at $checkUrl" })"
        }
    }
    { $_ -in 'local', 'remote', 'atomic', 'magnitude' } {
        $useEnv = [ordered]@{}
        foreach ($k in $localEnv.Keys) { $useEnv[$k] = $localEnv[$k] }
        if ($Named) {
            $listing = Get-Named $Named $ServerUrl $ApiKey
            if (-not $Model) {
                if ($listing.Error) { throw "$($listing.Error)`nThe model name is unknown until $($Named.Label) answers. Fix that, or give -Model." }
                if ($listing.Models.Count -eq 0) { throw "$($Named.Label) at $ServerUrl lists no model. $($Named.NoModel)" }
                if ($listing.Models.Count -gt 1) { throw "$($Named.Label) at $ServerUrl lists more than one model: $(Format-Listed $listing). Pick one with -Model." }
                $Model = $listing.Models[0].Id
            }
            $listed = $listing.Models | Where-Object Id -eq $Model | Select-Object -First 1
            $useEnv.ANTHROPIC_MODEL = $Model
            $useEnv.ANTHROPIC_DEFAULT_HAIKU_MODEL = $Model
            if ($ApiKey) { $useEnv.ANTHROPIC_AUTH_TOKEN = $ApiKey }
            # Claude Code does not know this model name, so it would assume a 1M-token window and compact too late.
            if ($listed.Context) { $useEnv.CLAUDE_CODE_MAX_CONTEXT_TOKENS = [string]$listed.Context }
        }
        if (-not $settings.PSObject.Properties['env']) { $settings | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{}) }
        foreach ($k in $namedEnv) { $settings.env.PSObject.Properties.Remove($k) }
        foreach ($k in $useEnv.Keys) {
            if ($settings.env.PSObject.Properties[$k]) { $settings.env.$k = $useEnv[$k] }
            else { $settings.env | Add-Member -NotePropertyName $k -NotePropertyValue $useEnv[$k] }
        }
        foreach ($k in $legacyEnv) { $settings.env.PSObject.Properties.Remove($k) }
        foreach ($k in $localTop.Keys) {
            if ($settings.PSObject.Properties[$k]) { $settings.$k = $localTop[$k] }
            else { $settings | Add-Member -NotePropertyName $k -NotePropertyValue $localTop[$k] }
        }
        Write-Settings $settings
        Add-GitExclude
        if ($Named) {
            Write-Host "Switched to $($Named.Label.ToUpper()) at $BaseUrl ($Model) for new Claude Code sessions in: $Repo"
            if ($listing.Error) { Write-Warning $listing.Error }
            elseif (-not $listed) { Write-Warning "$($Named.Label) at $ServerUrl does not list $Model ($($Named.Listed): $(Format-Listed $listing))." }
        } elseif ($Use -eq 'remote') { Write-Host "Switched to REMOTE model at $BaseUrl for new Claude Code sessions in: $Repo" }
        else { Write-Host "Switched to LOCAL model for new Claude Code sessions in: $Repo" }
        if (-not $Named -and -not (Test-ServerUp $BaseUrl)) {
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
            foreach ($k in @($localEnv.Keys) + $namedEnv + $legacyEnv) { $settings.env.PSObject.Properties.Remove($k) }
            if (-not $settings.env.PSObject.Properties.Name) { $settings.PSObject.Properties.Remove('env') }
        }
        foreach ($k in $localTop.Keys) { $settings.PSObject.Properties.Remove($k) }
        if ($settings.PSObject.Properties.Name) { Write-Settings $settings }
        elseif (Test-Path -LiteralPath $settingsPath) { Remove-Item -LiteralPath $settingsPath }
        Write-Host "Switched to live CLAUDE for new Claude Code sessions in: $Repo"
    }
}
if ($Use -ne 'status') { Write-Host 'Start a NEW Claude conversation (or reload the VS Code window) for this to take effect.' }

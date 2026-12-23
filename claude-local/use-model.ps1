<#
.SYNOPSIS
  Switch Claude Code in a repo between live Claude (Anthropic), the local llama.cpp model, a
  llama.cpp server running on another computer on your network, Atomic Chat, and Magnitude.

.DESCRIPTION
  'local'  adds the local-model env keys to <Repo>\.claude\settings.local.json (merging with
           anything already in that file) and keeps that file out of git via .git\info\exclude.
           It asks the running llama-server for its model name and context size, so Claude Code
           shows the real name and compacts the conversation before the context is full. Start the
           server first, and run 'local' again after you start a different model.
           With nvidia\serve-models.ps1 (several models, loaded on demand) the rows of Claude Code's
           model menu are mapped to its models: -Opus, -Sonnet, -Fable, -Haiku (defaults qwen4,
           muse, flint, small), plus one extra row, -Custom (default loyal). Pick a row with /model to switch. Haiku also serves Claude Code's
           background requests, so it should be a model that is always loaded (small, on the CPU).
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
    # 'local'/'remote' with nvidia\serve-models.ps1: which of its models each model-menu row loads. A model
    # the server does not list is skipped. -Main is the model new sessions start on (default: -Opus).
    [string]$Opus = 'qwen4',
    [string]$Sonnet = 'muse',
    [string]$Fable = 'flint',
    [string]$Haiku = 'small',
    [string]$Custom = 'loyal',
    [string]$Main = '',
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
# Env keys only some modes set; removed on every switch.
$Tiers = 'OPUS', 'SONNET', 'FABLE', 'HAIKU'
$namedEnv = @('CLAUDE_CODE_MAX_CONTEXT_TOKENS', 'ANTHROPIC_CUSTOM_MODEL_OPTION', 'ANTHROPIC_CUSTOM_MODEL_OPTION_NAME',
              'ANTHROPIC_CUSTOM_MODEL_OPTION_DESCRIPTION') + @(foreach ($t in $Tiers) {
    foreach ($suffix in '', '_NAME', '_DESCRIPTION') { if ("$t$suffix" -ne 'HAIKU') { "ANTHROPIC_DEFAULT_${t}_MODEL$suffix" } }
})
# Names shown in Claude Code's model menu for the models the launchers serve (by their --alias).
$FriendlyNames = @{
    qwen4 = 'Qwen4 35B-A3B Unbound'; muse = 'Muse Glimmer 1.5 30B'; flint = 'Flint v1.1 40B-A2.5B'
    loyal = 'Loyal 6GB'; small = 'Qwen3.5 2B on CPU'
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

# What a llama-server serves, from /v1/models: one model (Router = $false) or, in router mode
# (nvidia\serve-models.ps1), every model it can load. Models: Id, Context (0 = unknown), Status.
# $null when nothing answers.
function Get-LlamaModels([string]$Url) {
    $r = Get-FromServer $Url '/v1/models'
    if (-not $r -or $r.Status -ne 200) { return $null }
    $data = @(($r.Content | ConvertFrom-Json).data)
    $router = [bool]($data | Where-Object { $_.PSObject.Properties['status'] })
    $models = @($data | ForEach-Object {
        $ctx = if ($_.PSObject.Properties['context_length']) { $_.context_length } elseif ($_.PSObject.Properties['meta']) { $_.meta.n_ctx } else { 0 }
        $status = if ($_.PSObject.Properties['status']) { $_.status.value } else { 'loaded' }
        [pscustomobject]@{ Id = $_.id; Context = [int]$ctx; Status = $status }
    })
    [pscustomobject]@{ Router = $router; Models = $models }
}

function Get-MenuName([string]$Id) {
    $name = if ($FriendlyNames[$Id]) { $FriendlyNames[$Id] } else { $Id }
    "$name (local)"
}

function Format-Listed($listing) { if ($listing.Models) { $listing.Models.Id -join ', ' } else { 'none' } }

# claude = no custom server configured; magnitude = Magnitude's Anthropic path; atomic = a real model name
# without the menu rows the llama-server modes write (those use the server's own names, or 'local' when
# it had none); local = loopback address; remote = anything else.
function Get-Mode($url, $model, $rows) {
    if (-not $url) { return 'claude' }
    $u = $null
    $isUri = [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$u)
    if ($isUri -and $u.AbsolutePath.TrimEnd('/') -eq $NamedServers.magnitude.Messages) { return 'magnitude' }
    if ($model -and $model -ne 'local' -and -not $rows) { return 'atomic' }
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
$current = Get-Mode $configuredUrl $configuredModel (Get-Env 'ANTHROPIC_DEFAULT_OPUS_MODEL')

switch ($Use) {
    'status' {
        Write-Host "Repo:   $Repo"
        Write-Host "Mode:   $current$(if ($configuredUrl) { " ($configuredUrl)" })"
        if ($configuredModel) { Write-Host "Name:   $configuredModel$(if (Get-Env 'CLAUDE_CODE_MAX_CONTEXT_TOKENS') { ", context $(Get-Env 'CLAUDE_CODE_MAX_CONTEXT_TOKENS') tokens" })" }
        $checkUrl = if ($configuredUrl) { $configuredUrl } else { $BaseUrl }
        $srv = $NamedServers[$current]
        if ($srv) {
            $root = ([uri]$checkUrl).GetLeftPart('Authority')
            $listing = Get-Named $srv $root (Get-Env 'ANTHROPIC_AUTH_TOKEN')
            if ($listing.Error) { Write-Host "Server: $($listing.Error)" }
            elseif ($listing.Models.Id -contains $configuredModel) { Write-Host "Server: up at $root, model $($srv.Listed)" }
            else { Write-Host "Server: up at $root, but this model is not $($srv.Listed) ($($srv.Listed): $(Format-Listed $listing)). Run '$current' again to switch." }
        } else {
            $served = Get-LlamaModels $checkUrl
            if (-not $served) { Write-Host "Server: not running at $checkUrl" }
            elseif ($served.Router) {
                Write-Host "Server: up at $checkUrl, router with $(($served.Models | ForEach-Object { "$($_.Id) ($($_.Status))" }) -join ', ')"
                $missing = if ($current -eq 'claude') { @() } else { @(@($configuredModel, (Get-Env 'ANTHROPIC_CUSTOM_MODEL_OPTION')) + @($Tiers | ForEach-Object { Get-Env "ANTHROPIC_DEFAULT_${_}_MODEL" }) |
                             Where-Object { $_ -and $served.Models.Id -notcontains $_ } | Select-Object -Unique) }
                if ($missing) { Write-Warning "The settings name models this server does not have: $($missing -join ', '). Run '$current' again." }
            } else {
                $one = $served.Models[0]
                Write-Host "Server: up at $checkUrl, serving $($one.Id)$(if ($one.Context) { ", context $($one.Context)" })"
                if ($current -eq 'claude') { }   # not used by this repo; nothing to compare
                elseif ($one.Id -match '[\\/]|\.gguf$') { Write-Warning "The server has no model name (--alias), so Claude Code can only call it 'local'. The launchers in nvidia\ set one." }
                elseif ($configuredModel -ne $one.Id) { Write-Warning "The settings say '$configuredModel' but the server runs '$($one.Id)'. Run '$current' again, then start a new Claude Code session." }
                $max = Get-Env 'CLAUDE_CODE_MAX_CONTEXT_TOKENS'
                if ($current -ne 'claude' -and $one.Context -and $max -ne "$($one.Context)") { Write-Warning "The settings give a $(if ($max) { "$max-token" } else { '1M-token (default)' }) context; the server has $($one.Context). Run '$current' again." }
            }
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
        } else {
            $served = Get-LlamaModels $BaseUrl
            $menu = [ordered]@{}   # tier -> model id
            if (-not $served) {
                $llamaNote = "No llama-server answered at $BaseUrl, so Claude Code gets the placeholder name 'local' and assumes a 1M-token context. Start the server, then run '$Use' again."
            } elseif (-not $served.Router) {
                $one = $served.Models[0]
                if ($one.Id -match '[\\/]|\.gguf$') {
                    $llamaNote = "The server has no model name (--alias), only its file: Claude Code shows 'local'. The launchers in nvidia\ set one."
                } else {
                    foreach ($t in $Tiers) { $menu[$t] = $one.Id }
                    $useEnv.ANTHROPIC_MODEL = $one.Id
                }
                if ($one.Context) { $useEnv.CLAUDE_CODE_MAX_CONTEXT_TOKENS = [string]$one.Context }
            } else {
                $ids = @($served.Models.Id)
                $want = [ordered]@{ OPUS = $Opus; SONNET = $Sonnet; FABLE = $Fable; HAIKU = $Haiku }
                foreach ($t in $want.Keys) {
                    if ($ids -contains $want[$t]) { $menu[$t] = $want[$t] }
                    else { Write-Warning "The server has no model '$($want[$t])' for the $t row ($($ids -join ', ')). Give -$($t.Substring(0,1) + $t.Substring(1).ToLower())." }
                }
                $first = if ($Main) { $Main } elseif ($menu.OPUS) { $menu.OPUS } else { @($menu.Values)[0] }
                if (-not $first -or $ids -notcontains $first) { throw "The server lists $($ids -join ', '); none of them is mapped. Give -Main and the row parameters." }
                # A row without a model loads the main one, not a Claude model name the server would refuse.
                foreach ($t in $Tiers) { if (-not $menu[$t]) { $menu[$t] = $first } }
                # The extra row, only when the server has that model (Loyal needs the patched build).
                if ($Custom -and $ids -contains $Custom -and @($menu.Values) -notcontains $Custom) {
                    $ctx = ($served.Models | Where-Object Id -eq $Custom | Select-Object -First 1).Context
                    $useEnv.ANTHROPIC_CUSTOM_MODEL_OPTION = $Custom
                    $useEnv.ANTHROPIC_CUSTOM_MODEL_OPTION_NAME = Get-MenuName $Custom
                    $useEnv.ANTHROPIC_CUSTOM_MODEL_OPTION_DESCRIPTION = "llama.cpp$(if ($ctx) { ", $([int]($ctx / 1024))K context" })"
                }
                $useEnv.ANTHROPIC_MODEL = $first
                # One window for every model: the smallest of the menu models, Haiku aside (background only).
                $menuIds = @($menu.Values) + @($useEnv['ANTHROPIC_CUSTOM_MODEL_OPTION'] | Where-Object { $_ })
                $ctxs = @($served.Models | Where-Object { $_.Id -ne $menu.HAIKU -and $menuIds -contains $_.Id -and $_.Context -gt 0 } | ForEach-Object Context)
                if ($ctxs) { $useEnv.CLAUDE_CODE_MAX_CONTEXT_TOKENS = [string](($ctxs | Measure-Object -Minimum).Minimum) }
            }
            foreach ($t in $menu.Keys) {
                $id = $menu[$t]
                $useEnv["ANTHROPIC_DEFAULT_${t}_MODEL"] = $id
                $useEnv["ANTHROPIC_DEFAULT_${t}_MODEL_NAME"] = Get-MenuName $id
                $ctx = ($served.Models | Where-Object Id -eq $id | Select-Object -First 1).Context
                $useEnv["ANTHROPIC_DEFAULT_${t}_MODEL_DESCRIPTION"] = "llama.cpp$(if ($ctx) { ", $([int]($ctx / 1024))K context" })"
            }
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
        if (-not $Named) {
            if ($llamaNote) { Write-Warning $llamaNote }
            if ($menu.Count) {
                Write-Host "Model:   $($useEnv.ANTHROPIC_MODEL)$(if ($useEnv.CLAUDE_CODE_MAX_CONTEXT_TOKENS) { ", context $($useEnv.CLAUDE_CODE_MAX_CONTEXT_TOKENS) tokens" })"
                if ($served.Router) {
                    Write-Host 'Menu rows (/model):'
                    foreach ($t in $Tiers) { Write-Host ("  {0,-7} {1}" -f ($t.Substring(0,1) + $t.Substring(1).ToLower()), (Get-MenuName $menu[$t])) }
                    if ($useEnv['ANTHROPIC_CUSTOM_MODEL_OPTION']) { Write-Host ("  {0,-7} {1}" -f 'extra', $useEnv.ANTHROPIC_CUSTOM_MODEL_OPTION_NAME) }
                    elseif ($Custom -and @($served.Models.Id) -notcontains $Custom) { Write-Host "  ($Custom is not on this server, so there is no extra row.)" }
                }
            }
        }
        if (-not $Named -and -not $served) {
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

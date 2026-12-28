<#
.SYNOPSIS
  Keep prompts that llama-server has already read in files, so it does not read them again after a
  restart, a model switch or in a new Claude Code session. Works with the Intel and NVIDIA launchers.

.DESCRIPTION
  Start the server with a cache name:  launch-qwen.ps1 -PromptCache claude-code  (intel\ or nvidia\).
  That turns on llama-server's slot files (--slot-save-path) and loads the named file, if it exists,
  as soon as the server is up.

  learn    Finds the part of the prompt that all new Claude Code sessions share (tool list, system
           prompt) and saves the state after it. Run it once after the first answer in one session, and
           again after the first answer in a session in a different repo. Run it again after a Claude
           Code update. Each run can only shorten the shared part, so a wrong guess corrects itself
           (-Reset starts over).
           Why it helps: Qwen4 is a hybrid model. The server can only resume it from checkpoints, and
           it makes those at user messages and at the end of a prompt. When the end of the system prompt
           differs (folder, git status), there is no checkpoint before the difference and the server
           reads all of it again. 'learn' has the server read exactly the shared part, which puts a
           checkpoint at its end.
  save     Saves the whole conversation the server has in memory, for example before a restart.
  restore  Loads a saved file. Replaces what the slot holds.
  list     Shows the saved files.

  A file only fits the model, embedding table and adapters it was made with. 'restore' refuses it
  otherwise, and the server then simply reads the prompt as usual.

  The files hold the text of your prompts (as tokens). They stay in prompt-cache\, which git ignores.
  Run this on the computer that runs the server.

.EXAMPLE
  .\scripts\prompt-cache.ps1 learn
  .\scripts\prompt-cache.ps1 save -Name big-refactor
  .\scripts\prompt-cache.ps1 restore -Name big-refactor
  .\scripts\prompt-cache.ps1 restore -Model qwen4        # nvidia\serve-models.ps1 (router): name the model
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('learn', 'save', 'restore', 'list')][string]$Action,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$Name = 'claude-code',
    [string]$Server = 'http://127.0.0.1:8080',
    # Model name, only for a server in router mode.
    [string]$Model = '',
    [int]$Slot = 0,
    # Shared parts shorter than this are not worth a file.
    [int]$MinTokens = 1000,
    # Forget what 'learn' found before.
    [switch]$Reset,
    # Wait this long for the server to come up (the launchers use it).
    [int]$WaitSec = 0
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Server = $Server.TrimEnd('/')

function Invoke-Server([string]$Path, $Body = $null) {
    $req = @{ Uri = "$Server$Path"; UseBasicParsing = $true; TimeoutSec = 3600 }
    if ($null -ne $Body) {
        if ($Model) { $Body.model = $Model }
        $req += @{ Method = 'Post'; ContentType = 'application/json'; Body = ($Body | ConvertTo-Json -Depth 5 -Compress) }
    }
    try { Invoke-RestMethod @req }
    catch {
        $detail = $_.ErrorDetails.Message
        if (-not $detail -and $_.Exception.Response) {
            $detail = (New-Object IO.StreamReader $_.Exception.Response.GetResponseStream()).ReadToEnd()
        }
        throw "$Path failed: $(if ($detail) { $detail } else { $_.Exception.Message })"
    }
}

# Arguments the server (or, in router mode, the model's own server process) was started with.
function Get-ServerArgs {
    $listed = @((Invoke-Server '/v1/models').data)
    $routed = @($listed | Where-Object { $_.PSObject.Properties['status'] })
    if ($routed) {
        if (-not $Model) { throw "This server is a router. Give -Model ($(($routed.id) -join ', '))." }
        $entry = $routed | Where-Object { $_.id -eq $Model } | Select-Object -First 1
        if (-not $entry) { throw "The server has no model '$Model'." }
        return @($entry.status.args)
    }
    $port = ([uri]$Server).Port
    $listener = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $listener) { throw "Nothing on this computer listens on port $port. Run this on the computer that runs the server." }
    $cmd = (Get-CimInstance Win32_Process -Filter "ProcessId=$($listener.OwningProcess)").CommandLine
    @([regex]::Matches($cmd, '"([^"]*)"|(\S+)') | ForEach-Object { if ($_.Groups[1].Success) { $_.Groups[1].Value } else { $_.Groups[2].Value } })
}

function Get-ArgValue([string[]]$List, [string[]]$Names) {
    for ($i = 0; $i -lt $List.Count - 1; $i++) { if ($Names -contains $List[$i]) { return $List[$i + 1] } }
    ''
}

# What the saved state depends on and the server does not check itself. It does check the layer count,
# the KV cache type and the context size.
function Get-Fingerprint([string[]]$List) {
    $parts = foreach ($opt in @('-m', '--model'), @('--ple'), @('--lora'), @('--lora-scaled'), @('-ctk', '--cache-type-k'), @('-ctv', '--cache-type-v')) {
        "$($opt[-1])=$(Get-ArgValue $List $opt)"
    }
    $parts -join ' '
}

# Arrays here come from [int[]]::new(): Windows PowerShell's ConvertTo-Json writes a New-Object array as an object.
# Tokens at the start of a slot file: magic, version, count, then the tokens. Current servers pack them as
# -1 (marker), format version, token count, tokens, media.
function Read-SlotTokens([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    try {
        $r = New-Object IO.BinaryReader $fs
        if ($r.ReadUInt32() -ne 0x67677371) { throw "$Path is not a llama.cpp slot file." }
        [void]$r.ReadUInt32()
        $n = $r.ReadUInt32()
        $bytes = $r.ReadBytes(4 * $n)
    } finally { $fs.Dispose() }
    $all = [int[]]::new($n)
    [Buffer]::BlockCopy($bytes, 0, $all, 0, $bytes.Length)
    if ($n -lt 3 -or $all[0] -ne -1) { return , $all }
    if ($all[1] -ne 1) { throw "Slot file token format $($all[1]) is newer than this script knows." }
    $tokens = [int[]]::new($all[2])
    [Array]::Copy($all, 3, $tokens, 0, $tokens.Length)
    , $tokens
}

function Save-Slot([string]$File) {
    $r = Invoke-Server "/slots/${Slot}?action=save" @{ filename = $File }
    if (-not $r.n_saved) { throw 'The server holds no prompt yet. Send a message first.' }
    $r
}

if ($WaitSec -gt 0) {
    $deadline = (Get-Date).AddSeconds($WaitSec)
    while ($true) {
        try { if ((Invoke-RestMethod "$Server/health" -TimeoutSec 2).status -eq 'ok') { break } } catch { }
        if ((Get-Date) -gt $deadline) { throw "No server at $Server after $WaitSec s." }
        Start-Sleep -Milliseconds 500
    }
    # A router answers before the model is loaded.
    while ($Model) {
        $entry = (Invoke-Server '/v1/models').data | Where-Object { $_.id -eq $Model } | Select-Object -First 1
        if (-not $entry) { throw "The server has no model '$Model'." }
        if (-not $entry.PSObject.Properties['status'] -or $entry.status.value -eq 'loaded') { break }
        if ($entry.status.PSObject.Properties['failed'] -and $entry.status.failed) { throw "Model '$Model' did not load." }
        if ((Get-Date) -gt $deadline) { throw "Model '$Model' is not loaded after $WaitSec s." }
        Start-Sleep -Milliseconds 500
    }
}

$serverArgs = Get-ServerArgs
$dir = Get-ArgValue $serverArgs @('--slot-save-path')
if (-not $dir) { throw 'The server has no --slot-save-path. Start it with the launcher''s -PromptCache option.' }
$fingerprint = Get-Fingerprint $serverArgs
$bin = Join-Path $dir "$Name.bin"
$info = Join-Path $dir "$Name.json"
$learned = Join-Path $dir "$Name.tokens"

function Write-Info($Tokens) {
    $o = [ordered]@{ fingerprint = $fingerprint; tokens = $Tokens; saved = (Get-Date -Format s) }
    [IO.File]::WriteAllText($info, ($o | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
}

switch ($Action) {
    'list' {
        Get-ChildItem -LiteralPath $dir -Filter *.json | ForEach-Object {
            $i = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
            $b = Join-Path $dir "$($_.BaseName).bin"
            [pscustomobject]@{ Name = $_.BaseName; Tokens = $i.tokens; Saved = $i.saved; Fits = ($i.fingerprint -eq $fingerprint)
                               MiB = if (Test-Path -LiteralPath $b) { [int]((Get-Item -LiteralPath $b).Length / 1MB) } else { 0 } }
        } | Format-Table -AutoSize
    }
    'save' {
        # A stopped save must not leave an old description next to a new, incomplete file.
        if (Test-Path -LiteralPath $info) { Remove-Item -LiteralPath $info }
        $r = Save-Slot "$Name.bin"
        Write-Info $r.n_saved
        Write-Host ("Saved {0:N0} tokens as '{1}' ({2:N0} MiB)." -f $r.n_saved, $Name, ($r.n_written / 1MB))
    }
    'restore' {
        if (-not (Test-Path -LiteralPath $info) -or -not (Test-Path -LiteralPath $bin)) { throw "No saved prompt '$Name' in $dir." }
        $i = Get-Content -LiteralPath $info -Raw | ConvertFrom-Json
        if ($i.fingerprint -ne $fingerprint) {
            throw "'$Name' was made with other settings, so it is not loaded.`n  saved:  $($i.fingerprint)`n  server: $fingerprint"
        }
        $r = Invoke-Server "/slots/${Slot}?action=restore" @{ filename = "$Name.bin" }
        if ($r.n_restored -ne $i.tokens) { throw "The server loaded $($r.n_restored) tokens instead of $($i.tokens)." }
        Write-Host ("Prompt cache '{0}': {1:N0} tokens loaded in {2:N1} s." -f $Name, $r.n_restored, ($r.timings.restore_ms / 1000))
    }
    'learn' {
        if ($Reset) { Remove-Item -LiteralPath $learned, $info, $bin -ErrorAction SilentlyContinue }
        $tmp = "$Name.learn.tmp"
        $tmpPath = Join-Path $dir $tmp
        try {
            [void](Save-Slot $tmp)
            $now = Read-SlotTokens $tmpPath
        } finally { Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue }

        $n = $now.Length
        $first = -not (Test-Path -LiteralPath $learned)
        if (-not $first) {
            $old = [int[]]@([IO.File]::ReadAllText($learned) -split ',')
            $n = [Math]::Min($old.Length, $now.Length)
            for ($k = 0; $k -lt $n; $k++) { if ($old[$k] -ne $now[$k]) { $n = $k; break } }
        }
        # An image is stored as token -1 and can't be part of a token prompt.
        $image = [Array]::IndexOf($now, -1)
        if ($image -ge 0) { $n = [Math]::Min($n, $image) }
        if ($n -lt $MinTokens) { throw "Only $n tokens in common with the session before (-MinTokens $MinTokens). Is this a Claude Code session on the same model? -Reset starts over." }

        if (-not $first -and $n -eq $old.Length -and -not (Test-Path -LiteralPath $info)) {
            throw 'This is still the first session. Start a session in a different repo, wait for its first answer and run learn again.'
        }
        if (-not $first -and $n -eq $old.Length -and (Get-Content -LiteralPath $info -Raw | ConvertFrom-Json).fingerprint -eq $fingerprint) {
            Write-Host ("Nothing new: the shared part is still {0:N0} tokens." -f $n)
            return
        }
        $shared = [int[]]::new($n)
        [Array]::Copy($now, $shared, $n)
        if ($first) {
            [IO.File]::WriteAllText($learned, ($shared -join ','))
            Write-Host ("First session noted ({0:N0} tokens). Now start a session in a different repo, wait for its first answer and run learn again." -f $n)
            return
        }
        Write-Host ("Shared part: {0:N0} tokens. The server reads it now (up to a few minutes on the Intel iGPU)..." -f $n)
        $r = Invoke-Server '/completion' @{ prompt = $shared; n_predict = 0; cache_prompt = $true; id_slot = $Slot }
        if ($r.timings.cache_n + $r.timings.prompt_n -ne $n) { throw "The server read $($r.timings.cache_n + $r.timings.prompt_n) tokens instead of $n." }
        if (Test-Path -LiteralPath $info) { Remove-Item -LiteralPath $info }
        $s = Save-Slot "$Name.bin"
        [IO.File]::WriteAllText($learned, ($shared -join ','))
        Write-Info $s.n_saved
        Write-Host ("Saved as '{0}' ({1:N0} MiB). Start the server with -PromptCache {0} to load it." -f $Name, ($s.n_written / 1MB))
    }
}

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
  watch    Does 'learn' and 'restore' by itself until the server stops. nvidia\serve-models.ps1 starts it.
           It samples each new conversation once when the server is idle (a temporary file, up to ~1 GB)
           and never loads a model. Messages also go to prompt-cache\<name>.log.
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
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('learn', 'watch', 'save', 'restore', 'list')][string]$Action,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$Name = 'claude-code',
    [string]$Server = 'http://127.0.0.1:8080',
    # Model name, only for a server in router mode.
    [string]$Model = '',
    [int]$Slot = 0,
    # Shared parts shorter than this are not worth a file.
    [int]$MinTokens = 1000,
    # Forget what 'learn' found before.
    [switch]$Reset,
    # watch: longer conversations are not sampled, their files are too large.
    [int]$MaxSample = 48000,
    # watch: the server must be idle this long before it is used.
    [int]$IdleSec = 5,
    # Wait this long for the server to come up (the launchers use it).
    [int]$WaitSec = 0
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Server = $Server.TrimEnd('/')

function Invoke-Server([string]$Path, $Body = $null) {
    $req = @{ Uri = "$Server$Path"; UseBasicParsing = $true; TimeoutSec = 3600 }
    if ($null -ne $Body) {
        if ($Model) {
            $Body.model = $Model
            # the watcher must not load a model
            if ($Action -eq 'watch') { $req.Uri += $(if ($Path.Contains('?')) { '&' } else { '?' }) + 'autoload=false' }
        }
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
    while ($Model -and $Action -ne 'watch') {
        $entry = (Invoke-Server '/v1/models').data | Where-Object { $_.id -eq $Model } | Select-Object -First 1
        if (-not $entry) { throw "The server has no model '$Model'." }
        if (-not $entry.PSObject.Properties['status'] -or $entry.status.value -eq 'loaded') { break }
        if ($entry.status.PSObject.Properties['failed'] -and $entry.status.failed) { throw "Model '$Model' did not load." }
        if ((Get-Date) -gt $deadline) { throw "Model '$Model' is not loaded after $WaitSec s." }
        Start-Sleep -Milliseconds 500
    }
}

# In a router the arguments are known before the model is loaded.
$serverArgs = Get-ServerArgs
$dir = Get-ArgValue $serverArgs @('--slot-save-path')
if (-not $dir) { throw 'The server has no --slot-save-path. Start it with the launcher''s -PromptCache option.' }
$fingerprint = Get-Fingerprint $serverArgs
$bin = Join-Path $dir "$Name.bin"
$info = Join-Path $dir "$Name.json"
$learned = Join-Path $dir "$Name.tokens"
# The watcher's last conversation that did not match the learned part.
$pending = Join-Path $dir "$Name.pending"

function Write-Info($Tokens) {
    $o = [ordered]@{ fingerprint = $fingerprint; tokens = $Tokens; saved = (Get-Date -Format s) }
    [IO.File]::WriteAllText($info, ($o | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
}

function Read-Tokens([string]$Path) { , ([int[]]@([IO.File]::ReadAllText($Path) -split ',')) }
function Write-Tokens([string]$Path, [int[]]$Tokens) { [IO.File]::WriteAllText($Path, ($Tokens -join ',')) }

function Get-CommonLength([int[]]$A, [int[]]$B) {
    $n = [Math]::Min($A.Length, $B.Length)
    for ($k = 0; $k -lt $n; $k++) { if ($A[$k] -ne $B[$k]) { return $k } }
    $n
}

function Get-FirstTokens([int[]]$Tokens, [int]$Count) {
    $part = [int[]]::new($Count)
    [Array]::Copy($Tokens, $part, $Count)
    , $part
}

# Tokens of the conversation in the slot, up to the first image (token -1), which can't be part of a token prompt.
function Get-SlotSample {
    $tmpPath = Join-Path $dir "$Name.learn.tmp"
    try {
        [void](Save-Slot "$Name.learn.tmp")
        $now = Read-SlotTokens $tmpPath
    } finally { Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue }
    $image = [Array]::IndexOf($now, -1)
    if ($image -ge 0) { $now = Get-FirstTokens $now $image }
    , $now
}

# True when the saved file is the learned part and fits this server.
function Test-SharedSaved([int]$Count) {
    if (-not (Test-Path -LiteralPath $info) -or -not (Test-Path -LiteralPath $bin)) { return $false }
    $i = Get-Content -LiteralPath $info -Raw | ConvertFrom-Json
    $i.tokens -eq $Count -and $i.fingerprint -eq $fingerprint
}

# The server reads the shared part and saves it. Another session can take the slot in between, so check the
# file before it replaces the old one. Returns its size in MiB, or 0 when other sessions kept interfering.
function Save-Shared([int[]]$Shared) {
    $tmpPath = Join-Path $dir "$Name.new.tmp"
    try {
        for ($try = 1; $try -le 3; $try++) {
            $r = Invoke-Server '/completion' @{ prompt = $Shared; n_predict = 0; cache_prompt = $true; id_slot = $Slot }
            $read = $r.timings.cache_n + $r.timings.prompt_n
            if ($read -ne $Shared.Length) { throw "The server read $read tokens instead of $($Shared.Length)." }
            $s = Save-Slot "$Name.new.tmp"
            $saved = Read-SlotTokens $tmpPath
            if ($saved.Length -eq $Shared.Length -and (Get-CommonLength $saved $Shared) -eq $Shared.Length) {
                if (Test-Path -LiteralPath $info) { Remove-Item -LiteralPath $info }
                Move-Item -LiteralPath $tmpPath -Destination $bin -Force
                Write-Tokens $learned $Shared
                Write-Info $s.n_saved
                return [Math]::Max(1, [int]($s.n_written / 1MB))
            }
            Write-Host "Another session used the server during the save (try $try of 3)."
        }
    } finally { Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue }
    0
}

function Restore-Saved {
    if (-not (Test-Path -LiteralPath $info) -or -not (Test-Path -LiteralPath $bin)) { throw "No saved prompt '$Name' in $dir." }
    $i = Get-Content -LiteralPath $info -Raw | ConvertFrom-Json
    if ($i.fingerprint -ne $fingerprint) {
        throw "'$Name' was made with other settings, so it is not loaded.`n  saved:  $($i.fingerprint)`n  server: $fingerprint"
    }
    $r = Invoke-Server "/slots/${Slot}?action=restore" @{ filename = "$Name.bin" }
    if ($r.n_restored -ne $i.tokens) { throw "The server loaded $($r.n_restored) tokens instead of $($i.tokens)." }
    "Prompt cache '{0}': {1:N0} tokens loaded in {2:N1} s." -f $Name, $r.n_restored, ($r.timings.restore_ms / 1000)
}

function Write-Watch([string]$Text) {
    Write-Host "[prompt cache $Name] $Text"
    Add-Content -LiteralPath (Join-Path $dir "$Name.log") -Value "$(Get-Date -Format s) $Text" -Encoding ascii
}

# What a new conversation changes. Returns the shared part to save, or $null.
function Update-Learned([int[]]$Now) {
    $old = if (Test-Path -LiteralPath $learned) { Read-Tokens $learned } else { [int[]]::new(0) }
    $n = Get-CommonLength $old $Now
    if ($old.Length -and $n -eq $old.Length) { Remove-Item -LiteralPath $pending -ErrorAction SilentlyContinue; return $null }
    # Nearly the same: the learned part was a bit too long, e.g. learned from two sessions in one folder.
    if ($n -ge $MinTokens -and $n -ge 0.8 * $old.Length) { return , (Get-FirstTokens $Now $n) }
    # Another Claude Code version or setup: wait for a second session of it.
    if (Test-Path -LiteralPath $pending) {
        $before = Read-Tokens $pending
        $n = Get-CommonLength $before $Now
        if ($n -eq $before.Length) { return $null }   # the same conversation, now longer
        if ($n -ge $MinTokens) {
            Remove-Item -LiteralPath $pending
            return , (Get-FirstTokens $Now $n)
        }
    }
    Write-Tokens $pending $Now
    Write-Watch ("New kind of session noted ({0:N0} tokens). The next one, best in another repo, completes it." -f $Now.Length)
    $null
}

function Start-Watch {
    $loaded = $false; $sample = $false; $todo = $null; $last = 0; $task = $null; $since = Get-Date; $retry = Get-Date; $nextSample = Get-Date
    $listener = Get-NetTCPConnection -LocalPort ([uri]$Server).Port -State Listen | Select-Object -First 1
    $process = Get-Process -Id $listener.OwningProcess
    while (-not $process.HasExited) {
        Start-Sleep -Seconds 1
        try {
            if ($Model) {
                $entry = (Invoke-Server '/v1/models').data | Where-Object { $_.id -eq $Model } | Select-Object -First 1
                if (-not $entry -or $entry.status.value -ne 'loaded') { $loaded = $false; continue }
            }
            $s = @(Invoke-Server "/slots$(if ($Model) { "?model=$Model&autoload=false" })")[$Slot]
            $n = [int]$s.n_prompt_tokens
            if (-not $loaded) {
                $loaded = $true; $sample = $true; $last = 0; $task = $null; $since = Get-Date
                $have = if ((Test-Path -LiteralPath $learned) -and (Test-Path -LiteralPath $info)) { Read-Tokens $learned }
                if ($have -and -not (Test-SharedSaved $have.Length)) { $todo = $have }
                elseif ($have -and -not $s.is_processing -and $n -eq 0) {
                    Write-Watch (Restore-Saved)
                    $last = $have.Length
                    continue
                }
            }
            if ($s.is_processing -or "$($s.id_task)" -ne "$task") { $task = $s.id_task; $since = Get-Date }
            # Another conversation: shorter than the last one, or it reuses clearly less than the last one held.
            # The server reports the reused tokens only while it works on the request.
            if ($n -lt $last -or ($s.is_processing -and $s.n_prompt_tokens_processed -gt 0 -and $s.n_prompt_tokens_cache -lt 0.95 * $last)) { $sample = $true }
            if (-not $s.is_processing) { $last = $n }
            if ($s.is_processing -or ((Get-Date) - $since).TotalSeconds -lt $IdleSec -or (Get-Date) -lt $retry) { continue }
            if (-not $todo -and $sample -and (Get-Date) -ge $nextSample -and $n -ge $MinTokens -and $n -le $MaxSample) {
                $now = Get-SlotSample
                $sample = $false
                $todo = Update-Learned $now
                # It still matches, so there is no hurry to look again.
                if (-not $todo -and -not (Test-Path -LiteralPath $pending)) { $nextSample = (Get-Date).AddMinutes(10) }
            }
            if ($todo) {
                $mib = Save-Shared $todo
                if ($mib) {
                    Write-Watch ("Shared part of new sessions saved: {0:N0} tokens, {1:N0} MiB." -f $todo.Length, $mib)
                    $last = $todo.Length
                    $todo = $null
                } else { $retry = (Get-Date).AddMinutes(1) }
            }
        } catch {
            if ($process.WaitForExit(2000)) { break }
            if ($_.Exception.Message -match 'is not running') { $loaded = $false; continue }   # unloaded just now
            Write-Watch "$($_.Exception.Message -replace '\s+', ' ')"
            $retry = (Get-Date).AddMinutes(1)
        }
    }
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
    'restore' { Write-Host (Restore-Saved) }
    'learn' {
        if ($Reset) { Remove-Item -LiteralPath $learned, $pending, $info, $bin -ErrorAction SilentlyContinue }
        $now = Get-SlotSample
        $n = $now.Length
        $first = -not (Test-Path -LiteralPath $learned)
        if (-not $first) {
            $old = Read-Tokens $learned
            $n = Get-CommonLength $old $now
        }
        if ($n -lt $MinTokens) { throw "Only $n tokens in common with the session before (-MinTokens $MinTokens). Is this a Claude Code session on the same model? -Reset starts over." }
        if (-not $first -and $n -eq $old.Length -and -not (Test-Path -LiteralPath $info)) {
            throw 'This is still the first session. Start a session in a different repo, wait for its first answer and run learn again.'
        }
        if (-not $first -and $n -eq $old.Length -and (Test-SharedSaved $n)) {
            Write-Host ("Nothing new: the shared part is still {0:N0} tokens." -f $n)
            return
        }
        $shared = Get-FirstTokens $now $n
        if ($first) {
            Write-Tokens $learned $shared
            Write-Host ("First session noted ({0:N0} tokens). Now start a session in a different repo, wait for its first answer and run learn again." -f $n)
            return
        }
        Write-Host ("Shared part: {0:N0} tokens. The server reads it now (up to a few minutes on the Intel iGPU)..." -f $n)
        $mib = Save-Shared $shared
        if (-not $mib) { throw 'Other sessions kept using the server, so the shared part was not saved. Pause them and run learn again.' }
        Write-Host ("Saved as '{0}' ({1:N0} MiB). Start the server with -PromptCache {0} to load it." -f $Name, $mib)
    }
    'watch' { Start-Watch }
}

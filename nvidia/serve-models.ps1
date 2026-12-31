<#
.SYNOPSIS
  Serve several models from one llama-server (router mode) and load each on demand, by the model
  name in the request. Claude Code's model menu can then switch between them: claude-local\use-model.ps1
  local maps its rows (Opus, Sonnet, ...) to these names.

.DESCRIPTION
  Each model runs with the same arguments its launcher would use (launch-qwen.ps1, launch-muse.ps1,
  launch-inkling.ps1, launch-loyal.ps1, via their -PrintArgs switch). Where nvidia\tune-models.ps1 has saved tuned
  settings (tune-results\<model>-best.json), those are used instead of the launcher defaults. The
  arguments go into a preset file (nvidia\router\models.ini) that llama-server reads at start.

  Only one big model fits in 12 GB. The router keeps at most -ModelsMax models loaded and, before it
  loads one, unloads idle ones until the new one fits with -MarginMiB of VRAM to spare. A switch
  costs a model load (Qwen4 takes the longest). The prompt cache (all models except small,
  -NoCache turns it off) saves most of the reading after it: a model gets back the conversations it
  had before, and scripts\prompt-cache.ps1 watch learns what new Claude Code sessions share and loads
  it when the model starts. A model still reads what it has not seen yet, so the first switch within a
  conversation reads all of it. The files are in prompt-cache\ and hold your prompts. Stop the router
  with Ctrl+C: closing the window can lose the conversations that are only in RAM.

  'small' is Qwen3.5-2B on the CPU only (download tag small). use-model.ps1 gives it Claude Code's
  Haiku row, which Claude Code also uses for background requests (titles, summaries). Without it,
  each background request would unload the big model you are working with and load another.

  Loyal needs the llama-server from build-loyal.ps1 (build\patched\bin), which runs the other models
  too. It is in the default list once that build exists.

.EXAMPLE
  .\nvidia\serve-models.ps1                       # qwen4, muse, inkling, loyal (if built), small; qwen4 loaded at start
  .\nvidia\serve-models.ps1 -Models muse,qwen4 -Default muse
  .\nvidia\serve-models.ps1 -Settings @{ muse = @{ Spec = 'ngram'; Ctx = 131072 } }   # launcher parameters per model
  .\nvidia\serve-models.ps1 -PresetOnly           # write the preset file and show it, start nothing
#>
param(
    # Default: qwen4, muse, inkling, loyal (when the patched build exists), small. flint still works by name, once downloaded.
    [ValidateSet('qwen4', 'muse', 'inkling', 'flint', 'loyal', 'small')][string[]]$Models = @(),
    # Model loaded at start. '' = none (the first request loads one).
    [string]$Default = 'qwen4',
    # Launcher parameters per model, on top of the tuned settings: @{ muse = @{ Ctx = 32768 } }.
    [hashtable]$Settings = @{},
    # Ignore tune-results\<model>-best.json and use the launcher defaults.
    [switch]$NoTuned,
    # Keep no prompts on disk, for any model.
    [switch]$NoCache,
    # Disk space for the conversations of all models together. The least recently used go first.
    [int]$CacheDiskMiB = 30720,
    [int]$Port = 8080,
    [string]$ListenHost = '0.0.0.0',
    # Models loaded at the same time: one big model on the GPU plus 'small' on the CPU.
    [int]$ModelsMax = 2,
    # VRAM to keep free when the router decides which idle models to unload. 0 = off: then nothing
    # stops two big models from loading together, and the second fails.
    [int]$MarginMiB = 1024,
    # Context of 'small'. Background requests are short.
    [int]$SmallCtx = 32768,
    [switch]$PresetOnly,
    [string]$PresetPath = (Join-Path $PSScriptRoot 'router\models.ini'),
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$launchers = @{ qwen4 = 'launch-qwen.ps1'; muse = 'launch-muse.ps1'; inkling = 'launch-inkling.ps1'; flint = 'launch-flint.ps1'; loyal = 'launch-loyal.ps1' }
$tunedNames = @{ qwen4 = 'qwen'; muse = 'muse'; inkling = 'inkling'; flint = 'flint'; loyal = 'loyal' }
$exe = Find-LlamaExe 'llama-server'
$canLoyal = Test-LoyalBuild $exe
if (-not $Models) {
    $Models = @('qwen4', 'muse', 'inkling') + @(if ($canLoyal) { 'loyal' }) + @('small')
    if (-not $canLoyal) { Write-Host 'Loyal left out: it needs the patched build (.\nvidia\build-loyal.ps1).' }
} elseif ($Models -contains 'loyal' -and -not $canLoyal) {
    throw "Loyal needs the patched llama-server (.\nvidia\build-loyal.ps1); $exe has no Loyal patch."
}
if ($Default -and $Models -notcontains $Default) { throw "-Default $Default is not in -Models ($($Models -join ', '))." }

# RAM for conversations. Qwen4 and Flint keep their experts in RAM, so they get less. Loyal needs ~4 GiB
# for one full 128K context.
$cacheRam = @{ qwen4 = 4096; flint = 4096; inkling = 8192; muse = 8192; loyal = 8192 }

# The router sets these itself for each model.
$routerOwned = 'host', 'port', 'alias', 'a'

# Turns llama-server arguments into preset lines: '--ctx-size 65536' -> 'ctx-size = 65536',
# a flag without a value ('--jinja') -> 'jinja = true'.
function ConvertTo-PresetLines([string[]]$ServerArgs) {
    $lines = @()
    for ($i = 0; $i -lt $ServerArgs.Count; $i++) {
        $a = $ServerArgs[$i]
        if ($a -notmatch '^--?[A-Za-z]') { throw "Unexpected argument '$a' (a value without an option)." }
        $key = $a -replace '^--?', ''
        $next = if ($i + 1 -lt $ServerArgs.Count) { $ServerArgs[$i + 1] } else { $null }
        $hasValue = $null -ne $next -and ($next -notmatch '^--?[A-Za-z]')
        $value = if ($hasValue) { $i++; $next } else { 'true' }
        if ($routerOwned -contains $key) { continue }
        if ($value -match '[\r\n]') { throw "Value of $a has a line break; a preset can't hold it." }
        $lines += "$key = $value"
    }
    $lines
}

$out = @('version = 1', '', '; Written by nvidia\serve-models.ps1. Run it again after changing a launcher or tuning.', '')
$cacheNames = @{}
foreach ($m in $Models) {
    if ($m -eq 'small') {
        $small = Get-ModelPath 'Qwen3.5-2B-Q4_0.gguf'
        if (-not (Test-Path -LiteralPath $small)) { throw "Missing $small - run .\scripts\download-models.ps1 -Only small (or leave 'small' out of -Models)" }
        # CPU only (-dev none: no VRAM at all), no thinking: background requests want a quick answer.
        $out += '[small]'
        $out += ConvertTo-PresetLines @('-m', $small, '-dev', 'none', '-ngl', '0', '--ctx-size', $SmallCtx, '-np', '1',
                                        '-t', '8', '--jinja', '--reasoning', 'off', '-ctk', 'q8_0', '-ctv', 'q8_0', '-fa', 'on')
        if ($m -eq $Default) { $out += 'load-on-startup = true' }
        $out += ''
        continue
    }
    $p = @{ PromptCache = $(if ($m -eq 'qwen4') { 'claude-code' } else { "claude-code-$m" }); CacheDiskMiB = $CacheDiskMiB; CacheRamMiB = $cacheRam[$m] }
    $tunedFile = Join-Path $PSScriptRoot "tune-results\$($tunedNames[$m])-best.json"
    if (-not $NoTuned -and (Test-Path -LiteralPath $tunedFile)) {
        (Get-Content -LiteralPath $tunedFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $p[$_.Name] = $_.Value }
        Write-Host "$m : tuned settings from $tunedFile"
    }
    # One limit for the shared folder, also when a tuned file has its own.
    if ($PSBoundParameters.ContainsKey('CacheDiskMiB')) { $p.CacheDiskMiB = $CacheDiskMiB }
    if ($Settings[$m]) { foreach ($k in $Settings[$m].Keys) { $p[$k] = $Settings[$m][$k] } }
    if ($NoCache) { foreach ($k in 'PromptCache', 'CacheDiskMiB', 'CacheRamMiB') { $p.Remove($k) } }
    if ($p['PromptCache']) { $cacheNames[$m] = $p['PromptCache'] }
    $args1 = @(& (Join-Path $PSScriptRoot $launchers[$m]) @p -PrintArgs)
    if (-not $args1) { throw "$($launchers[$m]) printed no arguments." }
    $out += "[$m]"
    $out += ConvertTo-PresetLines $args1
    # Time to write the conversations to disk before the router ends the model's process (default 10 s).
    if ($args1 -contains '--cache-disk') { $out += 'stop-timeout = 120' }
    if ($m -eq $Default) { $out += 'load-on-startup = true' }
    $out += ''
}

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $PresetPath) | Out-Null
[IO.File]::WriteAllText($PresetPath, ($out -join "`n"), (New-Object Text.UTF8Encoding $false))
Write-Host "Preset file: $PresetPath"
if ($PresetOnly) { Get-Content -LiteralPath $PresetPath; return }

Show-Gpu
$serverArgs = @('--models-preset', $PresetPath, '--models-max', $ModelsMax, '--host', $ListenHost, '--port', $Port)
if ($MarginMiB -gt 0) { $serverArgs += '--models-memory-margin', $MarginMiB }
$serverArgs += $Extra
Write-Host "Command: $exe $($serverArgs -join ' ')"
Write-Host "Models: $($Models -join ', '). Point Claude Code at it with: .\claude-local\use-model.ps1 local -Repo <repo>"
foreach ($m in $cacheNames.Keys) { Start-PromptCacheWatch $cacheNames[$m] $Port $m }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

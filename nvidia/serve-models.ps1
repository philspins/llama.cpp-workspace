<#
.SYNOPSIS
  Serve several models from one llama-server (router mode) and load each on demand, by the model
  name in the request. Claude Code's model menu can then switch between them: claude-local\use-model.ps1
  local maps its rows (Opus, Sonnet, ...) to these names.

.DESCRIPTION
  Each model runs with the same arguments its launcher would use (launch-qwen.ps1, launch-muse.ps1,
  launch-flint.ps1, launch-loyal.ps1, via their -PrintArgs switch). Where nvidia\tune-models.ps1 has saved tuned
  settings (tune-results\<model>-best.json), those are used instead of the launcher defaults. The
  arguments go into a preset file (nvidia\router\models.ini) that llama-server reads at start.

  Only one big model fits in 12 GB. The router keeps at most -ModelsMax models loaded and, before it
  loads one, unloads idle ones until the new one fits with -MarginMiB of VRAM to spare. A switch
  costs a model load (Qwen4 and Flint take the longest), and the new model reads the whole
  conversation again on its first request. Switch models between tasks, not within one.

  With PromptCache in a model's settings (qwen4 only), scripts\prompt-cache.ps1 can save prompts to
  files, and the saved one is loaded at start when that model is the -Default. After a model switch,
  load it yourself: .\scripts\prompt-cache.ps1 restore -Model qwen4

  'small' is Qwen3.5-2B on the CPU only (download tag small). use-model.ps1 gives it Claude Code's
  Haiku row, which Claude Code also uses for background requests (titles, summaries). Without it,
  each background request would unload the big model you are working with and load another.

  Loyal needs the llama-server from build-loyal.ps1 (build\patched\bin), which runs the other models
  too. It is in the default list once that build exists.

.EXAMPLE
  .\nvidia\serve-models.ps1                       # qwen4, muse, flint, loyal (if built), small; qwen4 loaded at start
  .\nvidia\serve-models.ps1 -Models muse,qwen4 -Default muse
  .\nvidia\serve-models.ps1 -Settings @{ muse = @{ Spec = 'ngram'; Ctx = 131072 } }   # launcher parameters per model
  .\nvidia\serve-models.ps1 -PresetOnly           # write the preset file and show it, start nothing
#>
param(
    # Default: qwen4, muse, flint, loyal (when the patched build exists), small.
    [ValidateSet('qwen4', 'muse', 'flint', 'loyal', 'small')][string[]]$Models = @(),
    # Model loaded at start. '' = none (the first request loads one).
    [string]$Default = 'qwen4',
    # Launcher parameters per model, on top of the tuned settings: @{ muse = @{ Ctx = 32768 } }.
    [hashtable]$Settings = @{},
    # Ignore tune-results\<model>-best.json and use the launcher defaults.
    [switch]$NoTuned,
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

$launchers = @{ qwen4 = 'launch-qwen.ps1'; muse = 'launch-muse.ps1'; flint = 'launch-flint.ps1'; loyal = 'launch-loyal.ps1' }
$tunedNames = @{ qwen4 = 'qwen'; muse = 'muse'; flint = 'flint'; loyal = 'loyal' }
$exe = Find-LlamaExe 'llama-server'
$canLoyal = Test-LoyalBuild $exe
if (-not $Models) {
    $Models = @('qwen4', 'muse', 'flint') + @(if ($canLoyal) { 'loyal' }) + @('small')
    if (-not $canLoyal) { Write-Host 'Loyal left out: it needs the patched build (.\nvidia\build-loyal.ps1).' }
} elseif ($Models -contains 'loyal' -and -not $canLoyal) {
    throw "Loyal needs the patched llama-server (.\nvidia\build-loyal.ps1); $exe has no Loyal patch."
}
if ($Default -and $Models -notcontains $Default) { throw "-Default $Default is not in -Models ($($Models -join ', '))." }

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
$defaultCache = ''
foreach ($m in $Models) {
    if ($m -eq 'small') {
        $small = Join-Path $ModelsDir 'Qwen3.5-2B-Q4_0.gguf'
        if (-not (Test-Path -LiteralPath $small)) { throw "Missing $small - run .\scripts\download-models.ps1 -Only small (or leave 'small' out of -Models)" }
        # CPU only (-dev none: no VRAM at all), no thinking: background requests want a quick answer.
        $out += '[small]'
        $out += ConvertTo-PresetLines @('-m', $small, '-dev', 'none', '-ngl', '0', '--ctx-size', $SmallCtx, '-np', '1',
                                        '-t', '8', '--jinja', '--reasoning', 'off', '-ctk', 'q8_0', '-ctv', 'q8_0', '-fa', 'on')
        if ($m -eq $Default) { $out += 'load-on-startup = true' }
        $out += ''
        continue
    }
    $p = @{}
    $tunedFile = Join-Path $PSScriptRoot "tune-results\$($tunedNames[$m])-best.json"
    if (-not $NoTuned -and (Test-Path -LiteralPath $tunedFile)) {
        (Get-Content -LiteralPath $tunedFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $p[$_.Name] = $_.Value }
        Write-Host "$m : tuned settings from $tunedFile"
    }
    if ($Settings[$m]) { foreach ($k in $Settings[$m].Keys) { $p[$k] = $Settings[$m][$k] } }
    if ($m -eq $Default -and $p['PromptCache']) { $defaultCache = $p['PromptCache'] }
    $args1 = @(& (Join-Path $PSScriptRoot $launchers[$m]) @p -PrintArgs)
    if (-not $args1) { throw "$($launchers[$m]) printed no arguments." }
    $out += "[$m]"
    $out += ConvertTo-PresetLines $args1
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
if ($defaultCache) { Start-PromptCacheRestore $defaultCache $Port $Default }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

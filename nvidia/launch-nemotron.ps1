<#
.SYNOPSIS
  Serve Nemotron Cascade 3 30B-A3B or NemoChonk Nano 95B-A7B (hybrid MoE models, refusals edited out, text only) on a 12 GB NVIDIA GPU (CUDA).

  Both are larger than the VRAM. Without -CpuMoeLayers, llama.cpp chooses what goes to RAM and leaves -FitTarget MiB of VRAM free.
  NemoChonk needs almost all of 32 GB of RAM: close other programs first.

.EXAMPLE
  .\nvidia\launch-nemotron.ps1                     # Cascade 3, 128K context
  .\nvidia\launch-nemotron.ps1 -Model nemochonk -Ctx 32768
#>
param(
    [ValidateSet('cascade3', 'nemochonk')][string]$Model = 'cascade3',
    [string]$ModelPath = '',
    [int]$Ctx = 131072,
    [int]$Port = 8080,
    # Layers (from the first) whose experts stay in RAM (--n-cpu-moe). -1 = llama.cpp chooses.
    [int]$CpuMoeLayers = -1,
    [int]$FitTarget = 768,
    [int]$Parallel = 1,
    # 0 = llama.cpp default.
    [int]$Threads = 16,
    [int]$ThreadsBatch = 24,
    [string]$CpuMask = '0xFFFF',
    [string]$CpuMaskBatch = '0xFFFFFFFF',
    [int]$UBatch = 512,
    [ValidateSet('q8_0', 'q4_0', 'f16')][string]$CacheType = 'q8_0',
    # auto = memory map. none = read the whole model into memory.
    [ValidateSet('auto', 'none', 'mmap')][string]$LoadMode = 'auto',
    [string]$ListenHost = '0.0.0.0',
    [ValidateSet('none', 'ngram')][string]$Spec = 'none',
    [double]$Temp = 1.0,
    # NemoChonk only: low, high (its default) or max.
    [ValidateSet('default', 'low', 'high', 'max')][string]$ReasoningEffort = 'default',
    # Print the llama-server arguments (one per line) instead of starting it.
    [switch]$PrintArgs,
    # Prompt cache, as in launch-qwen.ps1.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    [int]$CacheDiskMiB = 0,
    [int]$CacheRamMiB = 0,
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$file = @{ cascade3 = 'Cascade3-30B-A3B-Abliterated-Q4_K_M.gguf'; nemochonk = 'NemoChonk-Nano-95B-A7B-Preview-Uncensored-GSQ-RCO-IQ2_S.gguf' }[$Model]
# Sampling from the model cards.
$sampling = @{ cascade3 = @('--top-p', '0.95', '--min-p', '0'); nemochonk = @('--top-p', '1.0', '--min-p', '0.005') }[$Model]
$path = if ($ModelPath) { $ModelPath } else { Get-ModelPath $file }
if (-not (Test-Path -LiteralPath $path)) { throw "Missing $path - run .\scripts\download-models.ps1 -Only $Model" }
$exe = Find-LlamaExe 'llama-server'
if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $path, '-fa', 'on', '-ctk', $CacheType, '-ctv', $CacheType, '--jinja', '--ctx-size', $Ctx, '--load-mode', $LoadMode,
    '--temp', $Temp.ToString([Globalization.CultureInfo]::InvariantCulture), '--top-k', '0'
) + $sampling + @('--repeat-penalty', '1', '--alias', $Model, '--no-context-shift', '--host', $ListenHost, '--port', $Port)
if ($CpuMoeLayers -ge 0) { $serverArgs += '-ngl', '999', '--n-cpu-moe', $CpuMoeLayers } else { $serverArgs += '--fit', 'on', '--fit-target', $FitTarget }
if ($ReasoningEffort -ne 'default') { $serverArgs += '--reasoning-effort', $ReasoningEffort }
if ($Spec -eq 'ngram') { $serverArgs += '--spec-type', 'ngram-mod' }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0) { $serverArgs += '-t', $Threads }
if ($ThreadsBatch -gt 0) { $serverArgs += '-tb', $ThreadsBatch }
if ($CpuMask) { $serverArgs += '--cpu-mask', $CpuMask, '--cpu-strict', '1' }
if ($CpuMaskBatch) { $serverArgs += '--cpu-mask-batch', $CpuMaskBatch }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

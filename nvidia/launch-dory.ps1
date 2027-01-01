<#
.SYNOPSIS
  Serve Dory 2.0 4B (NVIDIA, looped hybrid model, refusals edited out, text only) on a 12 GB NVIDIA GPU (CUDA).

  Needs the llama-server from build-dory.ps1 (build\dory\bin): no llama.cpp release can load this model yet.
  The model runs its 24 middle layers -Loops times per token. More loops: better answers, fewer tokens per answer,
  slower writing. NVIDIA recommends 2 to start with and 4 for hard work.

.EXAMPLE
  .\nvidia\launch-dory.ps1                 # 128K context, 2 loops
  .\nvidia\launch-dory.ps1 -Loops 4
#>
param(
    [string]$ModelPath = '',
    [ValidateRange(1, 4)][int]$Loops = 2,
    # per_loop = one attention KV cache per loop. last_loop = one for all loops: less VRAM, NVIDIA reports almost the same accuracy.
    [ValidateSet('per_loop', 'last_loop')][string]$LoopCache = 'per_loop',
    [int]$Ctx = 131072,
    [int]$Port = 8080,
    [int]$GpuLayers = 999,
    [int]$Parallel = 1,
    [int]$UBatch = 512,
    [ValidateSet('q8_0', 'q4_0', 'f16')][string]$CacheType = 'q8_0',
    [string]$ListenHost = '0.0.0.0',
    [ValidateSet('none', 'ngram')][string]$Spec = 'none',
    # The model card: temperature 1.0, top-p 0.95, no top-k.
    [double]$Temp = 1.0,
    # Print the llama-server arguments (one per line) instead of starting it.
    [switch]$PrintArgs,
    # Prompt cache, as in launch-qwen.ps1.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    [int]$CacheDiskMiB = 0,
    [int]$CacheRamMiB = 0,
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = if ($ModelPath) { $ModelPath } else { Get-ModelPath 'NVIDIA-Nemotron-Labs-Dory2.0-4B-CHiPS-Abliterated-Q8_0.gguf' }
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only dory" }
$exe = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\dory\bin\llama-server.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "Missing $exe - run .\nvidia\build-dory.ps1" }
if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $model, '-ngl', $GpuLayers, '-fa', 'on', '-ctk', $CacheType, '-ctv', $CacheType, '--jinja', '--ctx-size', $Ctx,
    '--override-kv', "dory2.num_loops=int:$Loops,dory2.recurrent_kv_cache_mode=str:$LoopCache",
    '--temp', $Temp.ToString([Globalization.CultureInfo]::InvariantCulture), '--top-k', '0', '--top-p', '0.95', '--min-p', '0', '--repeat-penalty', '1',
    '--alias', 'dory', '--no-context-shift', '--host', $ListenHost, '--port', $Port
)
if ($Spec -eq 'ngram') { $serverArgs += '--spec-type', 'ngram-mod' }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

<#
.SYNOPSIS
  Serve Inkling 2 Mini Uncensored (26B MoE, 3.4B active, image input) on a 12 GB NVIDIA GPU (CUDA).

  Default model: Abiray's Ortho RCO Q2_K_XL (10.07 GB), uncensored, with a fix for endless reasoning.
  Layers 6-17 run three times per token, layers 0-5 and 18-23 once. -CpuMoeLayers moves the experts of the
  first layers to the CPU, so up to 6 costs little speed.

  KV cache at 128K: 2.3 GiB with q8_0, 1.2 GiB with q4_0. The compute buffer grows with -UBatch.
  Effort levels none to max all work with the GGUF's own chat template.

.EXAMPLE
  .\nvidia\launch-inkling.ps1                           # 128K context, DSpark drafter, images on
  .\nvidia\launch-inkling.ps1 -Spec none -CpuMoeLayers 2
#>
param(
    [string]$ModelPath = '',
    [int]$Ctx = 131072,
    [int]$Port = 8080,
    [int]$GpuLayers = 99,
    # Layers (from the first) whose experts stay in RAM (--n-cpu-moe).
    [int]$CpuMoeLayers = 4,
    [int]$Parallel = 1,
    # 0 = llama.cpp default.
    [int]$Threads = 16,
    [int]$ThreadsBatch = 24,
    [string]$CpuMask = '0xFFFF',
    [string]$CpuMaskBatch = '0xFFFFFFFF',
    [int]$UBatch = 256,
    [ValidateSet('q8_0', 'q4_0', 'f16')][string]$CacheType = 'q8_0',
    [string]$ListenHost = '0.0.0.0',
    # dspark = the DSpark draft model (-DraftModel), dflash2 = a DFlash2 one, ngram = prompt lookup.
    [ValidateSet('none', 'dspark', 'dflash2', 'ngram', 'dspark+ngram', 'dflash2+ngram')][string]$Spec = 'dspark',
    [string]$DraftModel = '',
    [int]$SpecDraftMax = 2,
    # f16 = the vision projector on the CPU. none = text only.
    [ValidateSet('none', 'f16')][string]$Vision = 'f16',
    [string]$MmprojPath = '',
    # The model card: 0.6 for code and agents, 1.0 (with top-k 50) for chat.
    [double]$Temp = 0.6,
    [int]$TopK = 0,
    [ValidateSet('default', 'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max')][string]$ReasoningEffort = 'medium',
    # Print the llama-server arguments (one per line) instead of starting it, for nvidia\serve-models.ps1.
    [switch]$PrintArgs,
    # Prompt cache, as in launch-qwen.ps1.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    [int]$CacheDiskMiB = 0,
    [int]$CacheRamMiB = 0,
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"
$inv = [Globalization.CultureInfo]::InvariantCulture

$model = if ($ModelPath) { $ModelPath } else { Join-Path $ModelsDir 'Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf' }
$useDraft = $Spec -match '^(dspark|dflash2)'
$draft = if ($DraftModel) { $DraftModel } else { Join-Path $ModelsDir 'dspark-Inkling-2-Mini-Q8_0.gguf' }
$mmproj = if ($MmprojPath) { $MmprojPath } else { Join-Path $ModelsDir 'mmproj-Inkling-2-Mini-Uncensored-F16.gguf' }
foreach ($f in @($model) + @(if ($useDraft) { $draft }) + @(if ($Vision -ne 'none') { $mmproj })) { if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f" } }
$exe = Find-LlamaExe 'llama-server'
if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $model, '-ngl', $GpuLayers, '-fa', 'on', '-ctk', $CacheType, '-ctv', $CacheType, '--jinja', '--ctx-size', $Ctx,
    '--temp', $Temp.ToString($inv), '--top-k', $TopK, '--top-p', '1.0', '--min-p', '0', '--alias', 'inkling',
    '--host', $ListenHost, '--port', $Port
)
if ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($ReasoningEffort -ne 'default') { $serverArgs += '--reasoning-effort', $ReasoningEffort }
if ($Spec -ne 'none') {
    $types = @(if ($Spec -like 'dspark*') { 'draft-dspark' } elseif ($useDraft) { 'draft-dflash2' }) + @(if ($Spec -like '*ngram') { 'ngram-mod' })
    $serverArgs += '--spec-type', ($types -join ',')
    if ($useDraft) { $serverArgs += '--spec-draft-model', $draft, '--spec-draft-n-max', $SpecDraftMax }
}
if ($Vision -ne 'none') { $serverArgs += '--mmproj', $mmproj, '--no-mmproj-offload' } else { $serverArgs += '--no-mmproj' }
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

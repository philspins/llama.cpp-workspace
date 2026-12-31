<#
.SYNOPSIS
  Serve Qwen3.5 9B The Defiant Fable (uncensored, dense, image input) on a 12 GB NVIDIA GPU (CUDA).

  Default model: DavidAU's plusIQ-TOOLS MTP Q6_K with its 16-bit output layer changed to Q8_0, which frees
  0.9 GiB of VRAM and changes nothing else. Made with:
    llama-quantize --allow-requantize --output-tensor-type q8_0 <Q6_K file> <new file> Q6_K
  The MTP drafter is part of the file. Everything runs on the GPU; the vision projector stays on the CPU.

.EXAMPLE
  .\nvidia\launch-defiant.ps1                 # 128K context, MTP drafting, images on
  .\nvidia\launch-defiant.ps1 -Spec none
#>
param(
    [string]$ModelPath = '',
    [int]$Ctx = 131072,
    [int]$Port = 8080,
    [int]$GpuLayers = 99,
    [int]$Parallel = 1,
    # 0 = llama.cpp default. The CPU only encodes images.
    [int]$Threads = 0,
    [int]$UBatch = 512,
    [ValidateSet('q8_0', 'q4_0', 'f16')][string]$CacheType = 'q8_0',
    [string]$ListenHost = '0.0.0.0',
    [ValidateSet('none', 'mtp', 'ngram', 'mtp+ngram')][string]$Spec = 'mtp',
    [int]$SpecDraftMax = 2,
    # f16 = the vision projector on the CPU. none = text only.
    [ValidateSet('none', 'f16')][string]$Vision = 'f16',
    [string]$MmprojPath = '',
    # The model card: 0.6 for precise coding, 1.0 for general use.
    [double]$Temp = 0.6,
    [ValidateSet('default', 'low', 'medium', 'xhigh')][string]$ReasoningEffort = 'default',
    # Print the llama-server arguments (one per line) instead of starting it, for nvidia\serve-models.ps1.
    [switch]$PrintArgs,
    # Prompt cache, as in launch-qwen.ps1.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    [int]$CacheDiskMiB = 0,
    [int]$CacheRamMiB = 0,
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = if ($ModelPath) { $ModelPath } else { Join-Path $ModelsDir 'Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K-outQ8.gguf' }
$mmproj = if ($MmprojPath) { $MmprojPath } else { Join-Path $ModelsDir 'mmproj-Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-F16.gguf' }
foreach ($f in @($model) + @(if ($Vision -ne 'none') { $mmproj })) { if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f" } }
$exe = Find-LlamaExe 'llama-server'
if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $model, '-ngl', $GpuLayers, '-fa', 'on', '-ctk', $CacheType, '-ctv', $CacheType, '--jinja', '--ctx-size', $Ctx,
    '--temp', $Temp.ToString([Globalization.CultureInfo]::InvariantCulture), '--top-k', '20', '--top-p', '0.95', '--min-p', '0', '--alias', 'defiant',
    '--host', $ListenHost, '--port', $Port
)
if ($ReasoningEffort -ne 'default') { $serverArgs += '--reasoning-effort', $ReasoningEffort }
if ($Spec -ne 'none') {
    $serverArgs += '--spec-type', ((@(if ($Spec -like 'mtp*') { 'draft-mtp' }) + @(if ($Spec -like '*ngram') { 'ngram-mod' })) -join ',')
    if ($Spec -like 'mtp*') { $serverArgs += '--spec-draft-n-max', $SpecDraftMax }
}
if ($Vision -ne 'none') { $serverArgs += '--mmproj', $mmproj, '--no-mmproj-offload' } else { $serverArgs += '--no-mmproj' }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0) { $serverArgs += '-t', $Threads }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

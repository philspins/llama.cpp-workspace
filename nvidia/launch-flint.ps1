<#
.SYNOPSIS
  Serve Flint v1.1 (39.8B MoE coding model, ~2.5B active per token) on a 12 GB NVIDIA GPU (CUDA),
  set up like kingjones777's "Flint 1.1 Uncensored" build, in formats the CUDA backend runs.
  Install llama.cpp first:  .\nvidia\install-llama.ps1
  Download the files:       .\scripts\download-models.ps1 -Only flint,flint-lora,flint-draft

  The kingjones777 recipe (Flint-1.1-Uncensored-40B-A2.5B-ROCmFP4-GGUF, measured on Strix Halo):
    - Flint v1.1 with AtomicChat's refusal-removal adapter at strength 1.0
    - experts at 4.5 bits; attention, shared experts, layers 0-1, embedding and output at Q8_0
    - DFlash2 draft model (incoai/Flint-DFlash2, Q8_0) drafting 3 tokens, plus prompt lookup
    - 64K context
  Its ROCmFP4 file does not load on CUDA. Unsloth's UD-Q4_K_XL has the same layout in CUDA formats
  (experts Q4_K, their down projections Q5_K; everything else Q8_0), so this script loads it and
  applies the adapter at load time (--lora). That gives the same weights as merging it. -Spec ngram
  is llama.cpp's prompt lookup (ngram-mod).

  Memory plan (UD-Q4_K_XL, 23.4 GiB):
    experts      ~22 GiB, ~0.45 GiB per MoE layer (layers 2-48) -> the first -CpuMoeLayers layers in RAM
    everything else ~2 GiB -> GPU, with the draft model (0.4 GiB), the KV cache and compute buffers
  The KV cache is small: only 14 of the 49 layers attend to the whole context (~15 KB per token with
  q8_0, ~1 GiB at 64K); the other 35 use a 513-token window. Each layer moved to the GPU speeds up
  generation and costs ~0.45 GiB. .\nvidia\tune-models.ps1 finds the best split for this machine.

  Generation settings are Flint's own (temperature 1.0, top-p 0.95, top-k 20). Flint always thinks,
  and its chat template keeps each turn's reasoning in the history, as its card asks.

.EXAMPLE
  .\nvidia\launch-flint.ps1                              # the recipe above, 64K context
  .\nvidia\launch-flint.ps1 -Ctx 131072 -CpuMoeLayers 40 # more context, two fewer expert layers on the GPU
  .\nvidia\launch-flint.ps1 -LoraScale 0                 # plain Flint v1.1, without the adapter
  .\nvidia\launch-flint.ps1 -Spec ngram -MoeCacheFit     # prompt lookup only, MoE cache picks the split
  .\nvidia\launch-flint.ps1 -ReasoningBudget 8192        # cap the thinking if it runs on
  .\nvidia\launch-flint.ps1 -Quant q3                    # UD-Q3_K_XL (download tag flint-q3)
#>
param(
    # GGUF to serve. Default: the -Quant download in the models folder.
    [string]$ModelPath = '',
    [ValidateSet('q4', 'q3')][string]$Quant = 'q4',
    [int]$Ctx = 65536,
    [int]$Port = 8080,
    # Number of layers (from the first) whose MoE experts stay in system RAM. Layers 0 and 1 have no
    # experts, so 38 keeps 36 of the 47 expert layers in RAM. 0 = all experts on the GPU.
    [int]$CpuMoeLayers = 38,
    [ValidateSet('dio', 'none', 'mmap')][string]$LoadMode = 'dio',
    # Server slots (-np). 1 suits a single client such as Claude Code.
    [int]$Parallel = 1,
    # CPU threads for the CPU-side experts. 0 = llama.cpp default.
    [int]$Threads = 24,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512).
    [int]$UBatch = 2048,
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'q8_0',
    # V cache type, when it is to differ from -CacheType. q4_0 frees VRAM at long context (about half
    # of the V cache) for a small loss of quality.
    [ValidateSet('', 'q8_0', 'q5_1', 'q5_0', 'q4_1', 'q4_0', 'f16')][string]$CacheTypeV = '',
    # Regex of tensors to keep in VRAM even when -CpuMoeLayers puts their layer in RAM, for example
    # 'blk\.38\.ffn_up_exps' (144 MiB) to use VRAM that is too little for a full layer (about 464 MiB).
    [string]$GpuTensors = '',
    # CPU placement. The i9-14900KF has its 8 P-cores (2 threads each) at logical CPUs 0-15 and the
    # E-cores at 16-31: -Threads 8 -CpuMask 0x5555 -CpuStrict runs one thread on each P-core.
    # -CpuMaskBatch and -ThreadsBatch do the same for prompt processing. -Prio: 0 normal, 2 high.
    [string]$CpuMask = '',
    [string]$CpuMaskBatch = '',
    [switch]$CpuStrict,
    [int]$ThreadsBatch = 0,
    [ValidateRange(-1, 3)][int]$Prio = 0,
    [string]$ListenHost = '0.0.0.0',
    # Strength of AtomicChat's refusal-removal adapter. 1.0 = as AtomicChat and kingjones777 use it, 0 = off.
    [double]$LoraScale = 1.0,
    [string]$LoraPath = '',
    # Speculative decoding: dflash2 = the DFlash2 draft model (-DraftModel), ngram = prompt lookup (drafts
    # from text already in the context, such as code being edited), dflash2+ngram = both. none = off.
    [ValidateSet('none', 'dflash2', 'ngram', 'dflash2+ngram')][string]$Spec = 'dflash2+ngram',
    [string]$DraftModel = '',
    # Most tokens the draft model drafts per step.
    [int]$SpecDraftMax = 3,
    # MoE cache, as in launch-qwen.ps1. -MoeCacheFit lets llama-server pick the expert split, the cache
    # size, the threads and the batch sizes; it does not run together with -Spec dflash2.
    [switch]$MoeCacheFit,
    [int]$MoeCacheMiB = 0,
    [ValidateRange(0.0, 1.0)][double]$MoeCacheCpuShare = 0,
    # Thinking budget in tokens. -1 = no limit. When it runs out, -ReasoningBudgetMessage is added and
    # the model must answer.
    [int]$ReasoningBudget = -1,
    [string]$ReasoningBudgetMessage = 'I have thought enough. I will now answer directly.',
    # Print the llama-server arguments (one per line) instead of starting it. nvidia\serve-models.ps1
    # uses this to build its model presets.
    [switch]$PrintArgs,
    # Prompt cache, as in launch-qwen.ps1: name of the saved prompt to load at start ('' = off), MiB of
    # disk for whole conversations (0 = off) and MiB of RAM for them (0 = llama.cpp default, 8192).
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    [int]$CacheDiskMiB = 0,
    [int]$CacheRamMiB = 0,
    # Any other llama-server arguments.
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$file = @{ q4 = 'flint-v1.1-UD-Q4_K_XL.gguf'; q3 = 'flint-v1.1-UD-Q3_K_XL.gguf' }[$Quant]
$model = if ($ModelPath) { $ModelPath } else { Join-Path $ModelsDir $file }
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only $(@{ q4 = 'flint'; q3 = 'flint-q3' }[$Quant])" }
$lora = if ($LoraPath) { $LoraPath } else { Join-Path $ModelsDir 'Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf' }
if ($LoraScale -ne 0 -and -not (Test-Path -LiteralPath $lora)) { throw "Missing $lora - run .\scripts\download-models.ps1 -Only flint-lora (or use -LoraScale 0)" }
$useDraft = $Spec -like 'dflash2*'
$draft = if ($DraftModel) { $DraftModel } else { Join-Path $ModelsDir 'Flint-DFlash2-Q8_0.gguf' }
if ($useDraft -and -not (Test-Path -LiteralPath $draft)) { throw "Missing $draft - run .\scripts\download-models.ps1 -Only flint-draft" }
if ($useDraft -and $MoeCacheFit) { throw '-MoeCacheFit does not run with -Spec dflash2. Use -Spec ngram, or give -CpuMoeLayers instead.' }
$exe = Find-LlamaExe 'llama-server'

# With -MoeCacheFit, llama-server picks the arguments below that were not given on this command line.
$given = @($PSBoundParameters.Keys)
function Test-Given([string]$Name) { -not $MoeCacheFit -or $given -contains $Name }

if (-not $PrintArgs) { Show-Gpu }

$inv = [Globalization.CultureInfo]::InvariantCulture
$serverArgs = @(
    '-m', $model,
    '-ngl', '99',
    '-fa', 'on',
    '-ctk', $CacheType, '-ctv', $(if ($CacheTypeV) { $CacheTypeV } else { $CacheType }),
    '--jinja',
    '--ctx-size', $Ctx,
    '--temp', '1.0', '--top-p', '0.95', '--top-k', '20', '--min-p', '0',
    '--alias', 'flint',
    '--host', $ListenHost, '--port', $Port
)
# --lora-scaled splits FNAME:SCALE at every ':', so a path with a drive letter can't be given with a
# scale. The server then runs in the adapter's folder and gets the bare file name.
$workDir = $null
if ($LoraScale -eq 1) { $serverArgs += '--lora', $lora }
elseif ($LoraScale -ne 0) {
    $workDir = Split-Path -Parent (Resolve-Path -LiteralPath $lora).Path
    $serverArgs += '--lora-scaled', ('{0}:{1}' -f (Split-Path -Leaf $lora), $LoraScale.ToString($inv))
}
if (Test-Given 'LoadMode') { $serverArgs += '--load-mode', $LoadMode }
if ($MoeCacheFit) { $serverArgs += '--moe-cache-fit' }
if ($Spec -ne 'none') {
    $types = @()
    if ($useDraft) { $types += 'draft-dflash2' }
    if ($Spec -like '*ngram') { $types += 'ngram-mod' }
    $serverArgs += '--spec-type', ($types -join ',')
    if ($useDraft) { $serverArgs += '--spec-draft-model', $draft, '--spec-draft-n-max', $SpecDraftMax }
}
# The first override that matches a tensor wins, so -ot must come before --n-cpu-moe and --cpu-moe.
if ($GpuTensors) { $serverArgs += '-ot', "$GpuTensors=CUDA0" }
if ($MoeCacheFit -and -not (Test-Given 'CpuMoeLayers')) { $serverArgs += '--cpu-moe' }
elseif ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($MoeCacheMiB -gt 0) {
    $serverArgs += '--moe-cache-mib', $MoeCacheMiB
    if ($MoeCacheCpuShare -gt 0) { $serverArgs += '--moe-cache-cpu-share', $MoeCacheCpuShare.ToString($inv) }
}
if ($ReasoningBudget -ge 0) { $serverArgs += '--reasoning-budget', $ReasoningBudget, '--reasoning-budget-message', $ReasoningBudgetMessage }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0 -and (Test-Given 'Threads')) { $serverArgs += '-t', $Threads }
if ($UBatch -gt 0 -and (Test-Given 'UBatch')) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
if ($ThreadsBatch -gt 0) { $serverArgs += '-tb', $ThreadsBatch }
if ($CpuMask) { $serverArgs += '-C', $CpuMask }
if ($CpuMaskBatch) { $serverArgs += '-Cb', $CpuMaskBatch }
if ($CpuStrict) { $serverArgs += '--cpu-strict', '1' }
if ($Prio -ne 0) { $serverArgs += '--prio', $Prio }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs -and $workDir) { throw '-LoraScale other than 0 or 1 needs the adapter folder as working directory, which a model preset cannot set.' }
if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
if ($workDir) { Push-Location -LiteralPath $workDir }
try { & $exe @serverArgs }
finally { if ($workDir) { Pop-Location } }
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

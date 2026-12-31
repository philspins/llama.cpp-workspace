<#
.SYNOPSIS
  Serve Muse Glimmer 1.5 30B Uncensored (dense 28B, image input) on a 12 GB NVIDIA GPU (CUDA).
  Install llama.cpp first:  .\nvidia\install-llama.ps1
  Download the files:       .\scripts\download-models.ps1 -Only muse,muse-mmproj,muse-draft

  The model file is AtomicChat's RCO IQ2_XXS_RL (9.1 GiB), with their refusal edit already in the
  weights (strength 1.1). Do not add the card's LoRA too: that applies the edit twice.

  Memory plan (12 GB):
    weights          9.1 GiB -> GPU (all 52 layers)
    DFlash2 drafter  1.5 GiB -> GPU (-Spec dflash2; Q4_0, the original Muse weights)
    KV cache         small: only 13 of the 52 layers attend to the whole context (~7 KiB per token
                     with q8_0, ~0.45 GiB at 64K); the other 39 use a 2048-token window
    vision projector 3.6 GiB -> system RAM (F16, as the card says for the CPU). Images are encoded on
                     the CPU, so each image takes some seconds before the model reads it.
  With the drafter, little is left for long contexts. If the server does not load, use -Spec ngram
  (no drafter) or a smaller -Ctx. .\nvidia\tune-models.ps1 measures what fits and what is fastest.

  Generation settings are the card's (temperature 1.0, top-k 64, top-p 0.95). The chat template is
  the GGUF's own with one local change (claude-local\muse-chat-template.jinja): Muse knows only the
  effort levels low, medium, high and xhigh (its default), and it has no thinking-off mode. Claude
  Code's other levels are mapped to the nearest one (minimal -> low, max -> xhigh).

.EXAMPLE
  .\nvidia\launch-muse.ps1                         # 64K context, DFlash2 drafter, images on
  .\nvidia\launch-muse.ps1 -Spec ngram -Ctx 131072 # no drafter: room for a longer context
  .\nvidia\launch-muse.ps1 -Vision none            # text only, saves 3.6 GiB of RAM
  .\nvidia\launch-muse.ps1 -ReasoningEffort medium # think less by default (requests can still choose)
  .\nvidia\launch-muse.ps1 -GpuLayers -1           # let llama-server put layers on the CPU if it must
#>
param(
    # GGUF to serve. Default: the 'muse' download in the models folder.
    [string]$ModelPath = '',
    [int]$Ctx = 65536,
    [int]$Port = 8080,
    # Layers on the GPU (-ngl). 99 = all. -1 = let llama-server's --fit choose, so the model loads with
    # some layers on the CPU (much slower) instead of failing when VRAM is short.
    [int]$GpuLayers = 99,
    # Server slots (-np). 1 suits a single client such as Claude Code.
    [int]$Parallel = 1,
    # CPU threads (image encoding runs on the CPU). 0 = llama.cpp default.
    [int]$Threads = 0,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512). The vocabulary is large
    # (202K tokens), so the compute buffer grows fast with it.
    [int]$UBatch = 512,
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'q8_0',
    [string]$ListenHost = '0.0.0.0',
    # Speculative decoding: dflash2 = the DFlash2 draft model (-DraftModel), ngram = prompt lookup (drafts
    # from text already in the context, such as code being edited), dflash2+ngram = both. none = off.
    [ValidateSet('none', 'dflash2', 'ngram', 'dflash2+ngram')][string]$Spec = 'dflash2',
    [string]$DraftModel = '',
    # Most tokens the draft model drafts per step. DFlash2 drafts a block at once; the card uses 15.
    [int]$SpecDraftMax = 15,
    # Image input. f16 = the vision projector on the CPU. none = text only (image requests fail).
    [ValidateSet('none', 'f16')][string]$Vision = 'f16',
    [string]$MmprojPath = '',
    # Put the projector on the GPU (faster image encoding). It needs 3.6 GiB of VRAM, so only with a
    # smaller model file or without the drafter.
    [switch]$VisionOnGpu,
    # Most tokens one image becomes (the card uses 4096). 0 = the model's default.
    [int]$ImageMaxTokens = 4096,
    # Server default effort when a request gives none. default = the template's (xhigh).
    [ValidateSet('default', 'low', 'medium', 'high', 'xhigh')][string]$ReasoningEffort = 'default',
    # Thinking budget in tokens. -1 = no limit.
    [int]$ReasoningBudget = -1,
    [string]$ReasoningBudgetMessage = 'I have thought enough. I will now answer directly.',
    # Use the GGUF's chat template as is, without the effort-level mapping.
    [switch]$OriginalTemplate,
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

$model = if ($ModelPath) { $ModelPath } else { Get-ModelPath 'Muse-Glimmer-1.5-30B-Uncensored-RCO-9800M-IQ2_XXS_RL.gguf' }
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only muse" }
$useDraft = $Spec -like 'dflash2*'
$draft = if ($DraftModel) { $DraftModel } else { Get-ModelPath 'dflash-Muse-Glimmer-1.5-30B-Q4_0.gguf', 'Glimmer-1.5-30B-DFlash2-309MiB-stock-IQ2_XXS.gguf' }
if ($useDraft -and -not (Test-Path -LiteralPath $draft)) { throw "Missing $draft - run .\scripts\download-models.ps1 -Only muse-draft (or use -Spec ngram)" }
$mmproj = if ($MmprojPath) { $MmprojPath } else { Get-ModelPath 'mmproj-Muse-Glimmer-1.5-30B-Uncensored-F16.gguf' }
if ($Vision -ne 'none' -and -not (Test-Path -LiteralPath $mmproj)) { throw "Missing $mmproj - run .\scripts\download-models.ps1 -Only muse-mmproj (or use -Vision none)" }
$template = Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-local\muse-chat-template.jinja'
$exe = Find-LlamaExe 'llama-server'

if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $model,
    '-fa', 'on',
    '-ctk', $CacheType, '-ctv', $CacheType,
    '--jinja',
    '--ctx-size', $Ctx,
    '--temp', '1.0', '--top-k', '64', '--top-p', '0.95', '--min-p', '0',
    '--alias', 'muse',
    '--host', $ListenHost, '--port', $Port
)
if ($GpuLayers -ge 0) { $serverArgs += '-ngl', $GpuLayers }
if (-not $OriginalTemplate) { $serverArgs += '--chat-template-file', $template }
if ($ReasoningEffort -ne 'default') { $serverArgs += '--reasoning-effort', $ReasoningEffort }
if ($Spec -ne 'none') {
    $types = @()
    if ($useDraft) { $types += 'draft-dflash2' }
    if ($Spec -like '*ngram') { $types += 'ngram-mod' }
    $serverArgs += '--spec-type', ($types -join ',')
    if ($useDraft) { $serverArgs += '--spec-draft-model', $draft, '--spec-draft-n-max', $SpecDraftMax }
}
if ($Vision -ne 'none') {
    $serverArgs += '--mmproj', $mmproj
    if (-not $VisionOnGpu) { $serverArgs += '--no-mmproj-offload' }
    if ($ImageMaxTokens -gt 0) { $serverArgs += '--image-max-tokens', $ImageMaxTokens }
} else { $serverArgs += '--no-mmproj' }
if ($ReasoningBudget -ge 0) { $serverArgs += '--reasoning-budget', $ReasoningBudget, '--reasoning-budget-message', $ReasoningBudgetMessage }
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

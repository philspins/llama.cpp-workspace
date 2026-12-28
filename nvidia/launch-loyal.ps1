<#
.SYNOPSIS
  Serve Loyal 6GB (a ternary Qwen3.8-27B, 5.7 GiB) fully on a 12 GB NVIDIA GPU (CUDA).
  Build the patched server first:  .\nvidia\build-loyal.ps1  (then .\nvidia\check-patched.ps1)
  Download the model:              .\scripts\download-models.ps1 -Only loyal,loyal-mmproj

  Stock llama.cpp releases can't run this model: they lack the weight rotation mode it uses
  ("explicit-post"). build-loyal.ps1 adds it to the same llama.cpp release as nvidia\bin, into
  build\patched\bin, which all the launchers then use, so Loyal can also run in serve-models.ps1.

  Memory plan: the weights (5.7 GiB) and everything else stay on the GPU. Only 16 of the 64 layers
  keep a KV cache (the other 48 are linear attention with a fixed ~150 MB state), ~32 KiB per token
  with q8_0 or ~64 KiB with f16. About 3.5-4 GiB is left for it: ~100K tokens with q8_0, ~55K with f16.
  .\nvidia\tune-models.ps1 measures what fits.

  Generation settings are the card's (temperature 1.0, top-p 0.95, top-k 20, min-p 0), except the
  presence penalty: the card suggests 1.5 for tool-calling chat, but it also says a penalty makes the
  model change names, IDs and code it must repeat exactly, which coding tools such as Claude Code's
  Edit rely on. The default here is 0.

  Image input: Loyal ships no vision projector, so -Vision f16 loads the stock Qwen3.8-27B one
  (download tag loyal-mmproj, on the CPU by default). Loyal's weight rotation is undone inside each
  matrix multiply, so the projector's output lands in the layout the model expects, but the ternary
  training may have weakened image understanding. Not tested; use -Vision none if images go wrong.

  The chat template is the GGUF's own with one local change (claude-local\loyal-chat-template.jinja):
  Claude Code sends effort levels (minimal, high, max) that the original rejects; they are mapped to
  low and xhigh.

.EXAMPLE
  .\nvidia\launch-loyal.ps1                         # 96K context, q8_0 KV cache
  .\nvidia\launch-loyal.ps1 -Ctx 49152 -CacheType f16
  .\nvidia\launch-loyal.ps1 -Spec ngram             # prompt lookup (drafts from text already in the context)
  .\nvidia\launch-loyal.ps1 -PresencePenalty 1.5    # the card's setting for tool-calling chat
  .\nvidia\launch-loyal.ps1 -Vision none            # text only
#>
param(
    [string]$ModelPath = '',
    [int]$Ctx = 98304,
    [int]$Port = 8080,
    # Server slots (-np). 1 suits a single client such as Claude Code.
    [int]$Parallel = 1,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512). Bigger is faster for long
    # prompts but needs a bigger compute buffer, which takes VRAM from the context.
    [int]$UBatch = 1024,
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'q8_0',
    [string]$ListenHost = '0.0.0.0',
    # Speculative decoding: ngram = prompt lookup (ngram-mod). The model has no MTP weights for draft-mtp.
    [ValidateSet('none', 'ngram')][string]$Spec = 'none',
    [double]$PresencePenalty = 0,
    # Thinking budget in tokens. -1 = no limit.
    [int]$ReasoningBudget = -1,
    [string]$ReasoningBudgetMessage = 'I have thought enough. I will now answer directly.',
    # Image input: f16 = the Qwen3.8-27B vision projector (885 MiB). none = text only.
    [ValidateSet('none', 'f16')][string]$Vision = 'f16',
    [string]$MmprojPath = '',
    # Put the projector on the GPU: faster image encoding, but ~1 GiB less VRAM for the context.
    [switch]$VisionOnGpu,
    # Use the GGUF's chat template as is, without the effort-level mapping.
    [switch]$OriginalTemplate,
    # llama-server.exe with Loyal's patch. Default: build\patched\bin (Get-LoyalExe in common.ps1).
    [string]$ServerExe = '',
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

$model = if ($ModelPath) { $ModelPath } else { Join-Path $ModelsDir 'loyal-6gb.gguf' }
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only loyal" }
$mmproj = if ($MmprojPath) { $MmprojPath } else { Join-Path $ModelsDir 'mmproj-F16.gguf' }
if ($Vision -ne 'none' -and -not (Test-Path -LiteralPath $mmproj)) { throw "Missing $mmproj - run .\scripts\download-models.ps1 -Only loyal-mmproj (or use -Vision none)" }
if (-not $ServerExe) { $ServerExe = Get-LoyalExe }
if (-not $ServerExe -or -not (Test-Path -LiteralPath $ServerExe)) { throw "No patched llama-server - run .\nvidia\build-loyal.ps1" }
if (-not (Test-LoyalBuild $ServerExe)) { throw "$ServerExe has no Loyal patch (its VERSION.txt does not mention explicit-post). Run .\nvidia\build-loyal.ps1." }
$template = Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-local\loyal-chat-template.jinja'

if (-not $PrintArgs) { Show-Gpu }

$inv = [Globalization.CultureInfo]::InvariantCulture
$serverArgs = @(
    '-m', $model,
    '-ngl', '99',
    '-fa', 'on',
    '-ctk', $CacheType, '-ctv', $CacheType,
    '--jinja',
    '--reasoning-format', 'deepseek',
    '--ctx-size', $Ctx,
    '--temp', '1.0', '--top-p', '0.95', '--top-k', '20', '--min-p', '0',
    '--presence-penalty', $PresencePenalty.ToString($inv),
    '--alias', 'loyal',
    '--host', $ListenHost, '--port', $Port
)
if (-not $OriginalTemplate) { $serverArgs += '--chat-template-file', $template }
if ($Spec -eq 'ngram') { $serverArgs += '--spec-type', 'ngram-mod' }
if ($Vision -ne 'none') {
    $serverArgs += '--mmproj', $mmproj
    if (-not $VisionOnGpu) { $serverArgs += '--no-mmproj-offload' }
}
if ($ReasoningBudget -ge 0) { $serverArgs += '--reasoning-budget', $ReasoningBudget, '--reasoning-budget-message', $ReasoningBudgetMessage }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $ServerExe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $ServerExe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

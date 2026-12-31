<#
.SYNOPSIS
  Serve Qwen4-35B-A3B-Unbound (RCO-IQ3_S, 26.2 GiB in 2 parts) on a 12 GB NVIDIA GPU (CUDA).
  Install llama.cpp first:  .\nvidia\install-llama.ps1
  Download the model:       .\scripts\download-models.ps1 -Only moe

  Memory plan (sizes from the GGUF tensor index):
    per_layer_token_embd  10.73 GiB -> CPU, rows read from disk on demand (-ot ... + --lazy-mode on)
    MoE experts           12.64 GiB -> split: the first -CpuMoeLayers layers in system RAM, the rest in VRAM
    everything else        2.82 GiB -> GPU (attention, shared weights, output)
  Each layer's experts are ~0.3 GiB. With 12 GB of VRAM, about 7 GiB is left for experts after the
  other weights, the KV cache, the compute buffers and the Windows desktop. The default of 24 CPU
  layers fits an RTX 3080 Ti (12 GB) with the other defaults (measured with .\nvidia\bench.ps1 and
  .\nvidia\find-max-ctx.ps1, see nvidia\README.md); tune it on another machine:
    - out-of-memory error at load  -> raise -CpuMoeLayers (e.g. 24)
    - nvidia-smi shows > 1 GiB free -> lower it by 2-3 at a time; each layer moved to the GPU is faster
  --fit (llama.cpp's automatic fitting) can't be used: it refuses to run when -ot is set.

  System RAM: the CPU-side experts (~6 GiB) plus the embedding rows Windows caches. 32 GB is plenty.
  -LoadMode dio reads weights with direct I/O, so the GPU-bound weights don't also stay in RAM
  (llama.cpp can't unmap them on Windows).

  Engram table precision (-Engram): part 2 of the download holds the per-layer embedding ("engram")
  table at IQ4_NL. -Engram q8 (the default) swaps in the publisher's standalone Q8_0 table (20.3 GiB,
  download with .\scripts\download-models.ps1 -Only engram-q8) via --ple; llama.cpp then skips part 2,
  so it can stay in the same folder. The table is CPU-side and read lazily from disk either way, so
  Q8_0 needs no extra VRAM; it trades disk space (and some file cache) for less quantization error.

  The defaults are the settings for Claude Code on an RTX 3080 Ti: 180K context, one slot, Q8_0
  engram table, vision projector on the CPU, and listening on all network addresses (no API key, so
  use it on a network you trust; -ListenHost 127.0.0.1 for this machine only).

.EXAMPLE
  .\nvidia\launch-qwen.ps1                             # the Claude Code settings (see above)
  .\nvidia\launch-qwen.ps1 -ListenHost 127.0.0.1       # this machine only
  .\nvidia\launch-qwen.ps1 -Engram iq4nl -Vision none  # without the engram-q8 and mmproj-q8 downloads
  .\nvidia\launch-qwen.ps1 -CpuMoeLayers 26 -Ctx 32768
  .\nvidia\launch-qwen.ps1 -MoeCacheFit                # all experts in RAM, the most used cached in VRAM: ~94 t/s decode vs ~65
  .\nvidia\launch-qwen.ps1 -MoeCacheFit -Spec mtp -SpecDraftMax 2   # ~110 t/s decode, slower prompts
  .\nvidia\launch-qwen.ps1 -Parallel 0                 # llama-server's default 4 slots, for several clients
  .\nvidia\launch-qwen.ps1 -Extra '--temp','0.6'
#>
param(
    # Part 1 of the model. Default: the RCO-IQ3_S download, or the version with the
    # MTPv6 drafter (scripts\make-models.ps1) if only that is there. Part 2 must sit next to
    # it with the same name ending in -00002-of-00002.gguf.
    [string]$ModelPath = '',
    [int]$Ctx = 180224,
    [int]$Port = 8080,
    # Number of layers (from the first) whose MoE experts stay in system RAM. 0 = all experts on the GPU.
    [int]$CpuMoeLayers = 24,
    [ValidateSet('dio', 'none', 'mmap')][string]$LoadMode = 'dio',
    # Server slots (-np). 0 = llama-server default (4). 1 suits a single client such as Claude Code,
    # so background requests can't evict the main conversation from the prompt cache.
    [int]$Parallel = 1,
    # CPU threads for the CPU-side experts. 0 = llama.cpp default. 24 was fastest on an i9-14900KF.
    [int]$Threads = 24,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512). Bigger reads prompts faster but
    # needs a bigger compute buffer in VRAM. .\nvidia\bench.ps1 measures it.
    [int]$UBatch = 2048,
    # KV cache type. f16 uses twice the VRAM of q8_0 per token of context, q4_0 about half. With -MoeCacheFit, q4_0
    # leaves more VRAM for the expert cache: 4-10% faster decode, same score in evals\longctx-eval.py up to 145K tokens.
    [ValidateSet('q4_0', 'q8_0', 'f16')][string]$CacheType = 'q8_0',
    # Host to listen on. 0.0.0.0 = all addresses, so other machines on the LAN can reach the server.
    [string]$ListenHost = '0.0.0.0',
    # Embedding (engram) table: q8 = standalone Q8_0 table (default), iq4nl = the one in part 2.
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'q8',
    # Image input: vision projector (mmproj) to load. none = text only (image requests fail with HTTP 500).
    # Download with .\scripts\download-models.ps1 -Only mmproj-q8 (586 MiB) or mmproj-bf16 (861 MiB).
    [ValidateSet('none', 'q8', 'bf16')][string]$Vision = 'q8',
    # Put the projector on the GPU (faster image encoding, but ~0.6-0.9 GiB more VRAM plus its compute
    # buffer). By default it runs on the CPU so it can't push the model or a large -Ctx out of VRAM.
    [switch]$VisionOnGpu,
    # Speculative decoding. mtp = draft tokens with the model's own multi-token-prediction layer
    # (blk.40.nextn, part 1 of the download; no extra file). dflash2 = draft with a separate DFlash2
    # model (-DraftModel). The full model then checks the drafts in one batch, so generation speeds up
    # when drafts are accepted. Uses extra VRAM.
    [ValidateSet('none', 'mtp', 'dflash2')][string]$Spec = 'none',
    # Draft model for -Spec dflash2, in llama.cpp's format (with the target's tokenizer; see
    # llama.cpp\docs\speculative.md). magnitudedev's Qwen4-35B-A3B-DFlash2-BF16.gguf does not load as is.
    [string]$DraftModel = '',
    # Most tokens drafted per step (llama.cpp default 3).
    [int]$SpecDraftMax = 0,
    # MoE cache (--moe-cache-mib): VRAM in MiB that keeps the most used of the CPU-side experts
    # (-CpuMoeLayers) on the GPU for decode. 0 = off. It takes VRAM like the GPU-side experts do.
    [int]$MoeCacheMiB = 0,
    # Share of the cache misses the CPU computes instead of uploading them once the cache is full (0 to 1).
    [ValidateRange(0.0, 1.0)][double]$MoeCacheCpuShare = 0,
    # Let llama-server pick the MoE cache arguments (--moe-cache-fit): the CPU-side experts, the cache
    # size, the load mode, the threads and the batch sizes. Only the ones you pass here are kept. All the
    # experts go to system RAM unless -CpuMoeLayers is given: llama-server counts the -ot below as a choice
    # of expert placement and then picks nothing. It does not run with -Spec dflash2.
    [switch]$MoeCacheFit,
    # Print the llama-server arguments (one per line) instead of starting it. nvidia\serve-models.ps1
    # uses this to build its model presets.
    [switch]$PrintArgs,
    # Prompt cache name, e.g. claude-code: lets scripts\prompt-cache.ps1 save prompts to files (in
    # prompt-cache\) and loads the one with this name when the server is up. '' = off.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    # Keep whole conversations on disk (prompt-cache\auto), up to this many MiB: they come back by themselves
    # after a clean stop or a model switch. 0 = off. Experimental in llama.cpp; the files hold your prompts and have
    # no checksum, so delete them when a resumed conversation turns to nonsense.
    [int]$CacheDiskMiB = 0,
    # RAM for conversations that lost the slot. 0 = llama.cpp default (8192). A conversation that does not fit
    # is not kept, on disk either; 123K tokens needed ~2 GB.
    [int]$CacheRamMiB = 0,
    # Any other llama-server arguments.
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = if ($ModelPath) { $ModelPath } else { Get-ModelPath 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf', 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf' }
$part2 = Get-ModelPath 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf', 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00002-of-00002.gguf'
$engramQ8 = Get-ModelPath 'Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only moe" }
if ($Engram -eq 'q8') {
    if (-not (Test-Path -LiteralPath $engramQ8) -or (Get-Item -LiteralPath $engramQ8).Length -ne 21760487616) {
        throw "Missing or incomplete $engramQ8 - run .\scripts\download-models.ps1 -Only engram-q8"
    }
} elseif (-not (Test-Path -LiteralPath $part2)) {
    throw "Missing $part2 - run .\scripts\download-models.ps1 -Only moe"
}
if ($Vision -ne 'none') {
    $mmproj = Get-ModelPath @{ q8 = 'mmproj-Q8_0.gguf'; bf16 = 'mmproj-BF16.gguf' }[$Vision]
    $mmprojSize = @{ q8 = 614194752; bf16 = 902822592 }[$Vision]
    if (-not (Test-Path -LiteralPath $mmproj) -or (Get-Item -LiteralPath $mmproj).Length -ne $mmprojSize) {
        throw "Missing or incomplete $mmproj - run .\scripts\download-models.ps1 -Only mmproj-$Vision"
    }
}
if ($Spec -eq 'dflash2' -and (-not $DraftModel -or -not (Test-Path -LiteralPath $DraftModel))) {
    throw "-Spec dflash2 needs -DraftModel <file>"
}
$exe = Find-LlamaExe 'llama-server'

# With -MoeCacheFit, llama-server picks the arguments below that were not given on this command line.
$given = @($PSBoundParameters.Keys)
function Test-Given([string]$Name) { -not $MoeCacheFit -or $given -contains $Name }

if (-not $PrintArgs) { Show-Gpu }

$serverArgs = @(
    '-m', $model,
    '-ngl', '99',                        # all layers on the GPU, except what the overrides below move off
    '-ot', 'per_layer_token_embd=CPU',   # keep the 10.7 GiB per-layer embedding table off the GPU
    '--lazy-mode', 'on',                 # embedding rows read on demand via their own mapping
    '-fa', 'on',                         # flash attention: needed for the quantized V cache, and faster on Ampere
    '-ctk', $CacheType, '-ctv', $CacheType,   # q8_0 (default): about half the memory of f16
    '--jinja',
    # The GGUF's template with Claude Code's effort levels (medium, max, minimal) mapped to ones it accepts
    '--chat-template-file', (Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-local\qwen4-chat-template.jinja'),
    '--ctx-size', $Ctx,
    '--temp', '0.7', '--top-p', '0.95', '--top-k', '20', '--repeat-penalty', '1.0',
    '--alias', 'qwen4',
    '--host', $ListenHost, '--port', $Port
)
if (Test-Given 'LoadMode') { $serverArgs += '--load-mode', $LoadMode }
if ($MoeCacheFit) { $serverArgs += '--moe-cache-fit' }
if ($Engram -eq 'q8') { $serverArgs += '--ple', $engramQ8 }   # replaces the IQ4_NL table in part 2
if ($Vision -ne 'none') {
    $serverArgs += '--mmproj', $mmproj
    if (-not $VisionOnGpu) { $serverArgs += '--no-mmproj-offload' }
}
if ($Spec -eq 'mtp') {
    $serverArgs += '--spec-type', 'draft-mtp'
}
if ($Spec -eq 'mtp' -and $DraftModel) { $serverArgs += '--spec-draft-model', $DraftModel }
if ($Spec -eq 'dflash2') { $serverArgs += '--spec-type', 'draft-dflash2', '--spec-draft-model', $DraftModel }
if ($Spec -ne 'none' -and $SpecDraftMax -gt 0) { $serverArgs += '--spec-draft-n-max', $SpecDraftMax }
if ($MoeCacheFit -and -not (Test-Given 'CpuMoeLayers')) { $serverArgs += '--cpu-moe' }
elseif ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($MoeCacheMiB -gt 0) {
    $serverArgs += '--moe-cache-mib', $MoeCacheMiB
    if ($MoeCacheCpuShare -gt 0) { $serverArgs += '--moe-cache-cpu-share', $MoeCacheCpuShare.ToString([Globalization.CultureInfo]::InvariantCulture) }
}
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0 -and (Test-Given 'Threads')) { $serverArgs += '-t', $Threads }
if ($UBatch -gt 0 -and (Test-Given 'UBatch')) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += Get-PromptCacheArgs $PromptCache $CacheDiskMiB $CacheRamMiB
$serverArgs += $Extra

if ($PrintArgs) { $serverArgs | ForEach-Object { "$_" }; return }
Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

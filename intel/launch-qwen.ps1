<#
.SYNOPSIS
  Serve Qwen4-35B-A3B-Unbound (RCO-IQ3_S, 26.2 GiB in 2 parts) on the Arc 140T GPU via Vulkan or SYCL.
  Download it first:  .\scripts\download-models.ps1 -Only uncensored

  Memory plan (measured from the GGUF tensor index):
    per_layer_token_embd  10.73 GiB -> stays on CPU, rows read from disk on demand (-ot ... + --lazy-mode on)
    MoE experts           12.64 GiB -> GPU
    everything else        2.82 GiB -> GPU
  ~15.5 GiB of weights on a GPU that can address ~17.9 GiB with Vulkan, plus KV cache, MTP layer and compute buffers.
  The defaults leave under 0.2 GiB of that free with a full context, so close browsers and other GPU apps.
  If loading fails with a GPU out-of-memory error, use -Spec ngram (frees ~0.75 GiB), or -CpuMoeLayers N to keep the
  experts of the first N layers off the GPU (~0.3 GiB per layer), e.g. -CpuMoeLayers 4. On this iGPU "GPU memory"
  IS system RAM, so that relieves the GPU limit but does not lower total RAM use.

  System RAM: the default -LoadMode dio reads the GPU-bound weights with Windows direct I/O
  (no file cache). With 'mmap', Windows can't unmap the parts already copied to the GPU (llama.cpp's
  unmap_fragment is a no-op on Windows), so those ~15.5 GiB sit in RAM twice during load. On a 32 GB
  machine that exhausted RAM and froze the system. --lazy-mode on still maps the embedding table
  on its own, whatever the load mode.

  Engram table precision (-Engram): part 2 of the download holds the per-layer embedding ("engram")
  table at IQ4_NL. -Engram q8 swaps in the publisher's standalone Q8_0 table (20.3 GiB, download with
  .\scripts\download-models.ps1 -Only engram-q8) via --ple; llama.cpp then skips part 2, so it can stay
  in the same folder. The table is CPU-side and read lazily from disk either way, so Q8_0 needs no
  extra GPU memory; it trades disk space (and some file cache) for less quantization error.

  The defaults are the fastest settings measured on this machine (2026-12-26, see WORKLOG.md). In tokens/s, empty / 16K deep:
    vulkan, f16 cache   reads 322 / 231, writes 15.4 / 13.6
    vulkan, q8_0 cache  reads 335 / 255, writes 14.9 / 12.8   (2026-12-27, needs the local Vulkan patch, see WORKLOG.md)
    sycl, q8_0 cache    reads 163 / 147, writes  4.2 /  3.8
  -Spec both then writes new code ~1.5x and repeated text (file edits) up to ~4x faster, and reads ~13% slower.
  Set the Windows power mode to 'Best power efficiency': 'Best performance' made this model slower.

.EXAMPLE
  .\intel\launch-qwen.ps1                     # build it first: .\intel\build.ps1 -Backend vulkan
  .\intel\launch-qwen.ps1 -PromptCache claude-code   # faster session starts, see scripts\prompt-cache.ps1
  .\intel\launch-qwen.ps1 -CacheType q8_0 -Ctx 49152  # longer context in the same memory, writes ~10% slower
  .\intel\launch-qwen.ps1 -Engram q8          # higher-precision Q8_0 embedding table
  .\intel\launch-qwen.ps1 -CpuMoeLayers 4 -Ctx 8192
  .\intel\launch-qwen.ps1 -LoadMode mmap      # the original behaviour
  .\intel\launch-qwen.ps1 -UBatch 512 -Threads 8    # settings from .\intel\bench.ps1
#>
param(
    # Which build of llama.cpp to run (build with .\intel\build.ps1 -Backend <name>).
    [ValidateSet('vulkan', 'sycl')][string]$Backend = 'vulkan',
    [int]$Ctx = 32768,
    [int]$Port = 8080,
    [int]$CpuMoeLayers = 0,
    [ValidateSet('dio', 'none', 'mmap')][string]$LoadMode = 'dio',
    # Server slots (-np). 1 suits a single client such as Claude Code: background requests can't evict
    # the main conversation from the prompt cache. 0 = llama-server default (4).
    [int]$Parallel = 1,
    # Embedding (engram) table: iq4nl = the one in part 2 (default), q8 = standalone Q8_0 table.
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'iq4nl',
    # CPU threads for the CPU-side work (experts kept off the GPU, the embedding table). 0 = llama.cpp default.
    [int]$Threads = 0,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512). Bigger reads prompts faster but
    # needs a bigger compute buffer (shared memory on this iGPU). .\intel\bench.ps1 measures it.
    [int]$UBatch = 0,
    # KV cache type. q8_0 takes about half the memory per token of context, f16 is a little faster.
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'f16',
    # Speculative decoding. mtp = draft tokens with the model's own multi-token-prediction layer (extra GPU memory).
    # ngram = copy text that repeats in the context. both = ngram first, then mtp. none = off.
    # Default: both with vulkan, none with sycl (mtp runs out of GPU memory there at 32K context).
    [ValidateSet('both', 'ngram', 'mtp', 'none')][string]$Spec = $(if ($Backend -eq 'vulkan') { 'both' } else { 'none' }),
    # Most tokens drafted per step with mtp. 3 was slower than 2.
    [int]$SpecDraftMax = 2,
    # RAM limit in MiB for conversations the server sets aside when another one starts, ~0.7-1.1 GB per long one.
    # llama-server's own default (8192) is more than this machine has free while the model is loaded.
    [int]$CacheRam = 2048,
    # Host to listen on. Use 0.0.0.0 to reach the server from other machines on the LAN.
    [string]$ListenHost = '127.0.0.1',
    # Prompt cache name, e.g. claude-code: lets scripts\prompt-cache.ps1 save prompts to files (in
    # prompt-cache\) and loads the one with this name when the server is up. '' = off.
    [ValidatePattern('^([A-Za-z0-9][A-Za-z0-9._-]*)?$')][string]$PromptCache = '',
    # Any other llama-server arguments.
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = Get-ModelPath 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'
$part2 = Get-ModelPath 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'
$engramQ8 = Get-ModelPath 'Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only uncensored" }
if ($Engram -eq 'q8') {
    if (-not (Test-Path -LiteralPath $engramQ8) -or (Get-Item -LiteralPath $engramQ8).Length -ne 21760487616) {
        throw "Missing or incomplete $engramQ8 - run .\scripts\download-models.ps1 -Only engram-q8"
    }
} elseif (-not (Test-Path -LiteralPath $part2)) {
    throw "Missing $part2 - run .\scripts\download-models.ps1 -Only uncensored"
}
$exe = Join-Path (Get-BuildDir $Backend) 'bin\llama-server.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "$exe not found (run .\intel\build.ps1 -Backend $Backend)" }

Use-BackendRuntime $Backend
if ($Backend -eq 'sycl') { $env:ONEAPI_DEVICE_SELECTOR = 'level_zero:0' }

$serverArgs = @(
    '-m', $model,
    '-ngl', '99',
    '-ot', 'per_layer_token_embd=CPU',   # keep the 10.7 GiB per-layer embedding table off the GPU
    '--load-mode', $LoadMode,            # dio: GPU-bound weights bypass the file cache (see above)
    '--lazy-mode', 'on',                 # embedding rows read on demand via their own mapping, in any load mode
    '--jinja',
    # The GGUF's template with Claude Code's effort levels (medium, max, minimal) mapped to ones it accepts
    '--chat-template-file', (Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-local\qwen4-chat-template.jinja'),
    '--ctx-size', $Ctx,
    '-ctk', $CacheType, '-ctv', $CacheType,
    '--temp', '0.7', '--top-p', '0.95', '--top-k', '20', '--repeat-penalty', '1.0',
    '--alias', 'qwen4',
    '--host', $ListenHost, '--port', $Port
)
if ($Engram -eq 'q8') { $serverArgs += '--ple', $engramQ8 }   # replaces the IQ4_NL table in part 2
if ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
$serverArgs += '--cache-ram', $CacheRam
if ($Threads -gt 0) { $serverArgs += '-t', $Threads }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
if ($Spec -ne 'none') { $serverArgs += '--spec-type', @{ both = 'ngram-mod,draft-mtp'; ngram = 'ngram-mod'; mtp = 'draft-mtp' }[$Spec] }
if ($Spec -in 'both', 'mtp') { $serverArgs += '--spec-draft-n-max', $SpecDraftMax }
if ($PromptCache) {
    $cacheDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'prompt-cache'
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $serverArgs += '--slot-save-path', $cacheDir
}
$serverArgs += $Extra

Write-Host "Command: $exe $($serverArgs -join ' ')"
if ($PromptCache) { Start-PromptCacheRestore $PromptCache $Port }
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

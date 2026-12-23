<#
.SYNOPSIS
  Serve Qwen4-35B-A3B-Unbound (RCO-IQ3_S, 26.2 GiB in 2 parts) on the Arc 140T GPU via SYCL.
  Download it first:  .\scripts\download-models.ps1 -Only uncensored

  Memory plan (measured from the GGUF tensor index):
    per_layer_token_embd  10.73 GiB -> stays on CPU, rows read from disk on demand (-ot ... + --lazy-mode on)
    MoE experts           12.64 GiB -> GPU
    everything else        2.82 GiB -> GPU
  ~15.5 GiB of weights on a GPU that can address ~16.4 GiB, plus KV cache and compute buffers.
  If loading fails with a GPU out-of-memory error, use -CpuMoeLayers N to keep the experts of the
  first N layers off the GPU (~0.3 GiB per layer), e.g. -CpuMoeLayers 4. On this iGPU "GPU memory"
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

.EXAMPLE
  .\intel\launch-qwen.ps1
  .\intel\launch-qwen.ps1 -Engram q8          # higher-precision Q8_0 embedding table
  .\intel\launch-qwen.ps1 -CpuMoeLayers 4 -Ctx 8192
  .\intel\launch-qwen.ps1 -LoadMode mmap      # the original behaviour
  .\intel\launch-qwen.ps1 -Parallel 1 -UBatch 512 -Threads 8   # settings from .\intel\bench.ps1
#>
param(
    [int]$Ctx = 16384,
    [int]$Port = 8080,
    [int]$CpuMoeLayers = 0,
    [ValidateSet('dio', 'none', 'mmap')][string]$LoadMode = 'dio',
    # Server slots (-np). 0 = llama-server default (4). Use 1 for a single client such as Claude Code,
    # so background requests can't evict the main conversation from the prompt cache.
    [int]$Parallel = 0,
    # Embedding (engram) table: iq4nl = the one in part 2 (default), q8 = standalone Q8_0 table.
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'iq4nl',
    # CPU threads for the CPU-side work (experts kept off the GPU, the embedding table). 0 = llama.cpp default.
    [int]$Threads = 0,
    # Prompt-processing micro-batch (-ub). 0 = llama.cpp default (512). Bigger reads prompts faster but
    # needs a bigger compute buffer (shared memory on this iGPU). .\intel\bench.ps1 measures it.
    [int]$UBatch = 0,
    # KV cache type. f16 is slightly faster and more precise but uses twice the memory per token of context.
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'q8_0',
    # Host to listen on. Use 0.0.0.0 to reach the server from other machines on the LAN.
    [string]$ListenHost = '127.0.0.1',
    # Any other llama-server arguments.
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'
$part2 = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'
$engramQ8 = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'
if (-not (Test-Path -LiteralPath $model)) { throw "Missing $model - run .\scripts\download-models.ps1 -Only uncensored" }
if ($Engram -eq 'q8') {
    if (-not (Test-Path -LiteralPath $engramQ8) -or (Get-Item -LiteralPath $engramQ8).Length -ne 21760487616) {
        throw "Missing or incomplete $engramQ8 - run .\scripts\download-models.ps1 -Only engram-q8"
    }
} elseif (-not (Test-Path -LiteralPath $part2)) {
    throw "Missing $part2 - run .\scripts\download-models.ps1 -Only uncensored"
}
$exe = Join-Path (Get-BuildDir 'sycl') 'bin\llama-server.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "$exe not found (run .\intel\build.ps1 -Backend sycl)" }

Use-OneApiEnv
$env:ONEAPI_DEVICE_SELECTOR = 'level_zero:0'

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
    '-ctk', $CacheType, '-ctv', $CacheType,   # q8_0 (default): quantized KV cache (uses flash attention, -fa auto)
    '--temp', '0.7', '--top-p', '0.95', '--top-k', '20', '--repeat-penalty', '1.0',
    '--alias', 'qwen4',
    '--host', $ListenHost, '--port', $Port
)
if ($Engram -eq 'q8') { $serverArgs += '--ple', $engramQ8 }   # replaces the IQ4_NL table in part 2
if ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0) { $serverArgs += '-t', $Threads }
if ($UBatch -gt 0) { $serverArgs += '-ub', $UBatch, '-b', [Math]::Max(2048, $UBatch) }
$serverArgs += $Extra

Write-Host "Command: $exe $($serverArgs -join ' ')"
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

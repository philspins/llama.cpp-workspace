<#
.SYNOPSIS
  Serve Qwen4-35B-A3B-Unbound (RCO-IQ3_S, 26.2 GiB in 2 parts) on a 12 GB NVIDIA GPU (CUDA).
  Install llama.cpp first:  .\nvidia\install-llama.ps1
  Download the model:       .\nvidia\download-models.ps1 -Only moe

  Memory plan (sizes from the GGUF tensor index):
    per_layer_token_embd  10.73 GiB -> CPU, rows read from disk on demand (-ot ... + --lazy-mode on)
    MoE experts           12.64 GiB -> split: the first -CpuMoeLayers layers in system RAM, the rest in VRAM
    everything else        2.82 GiB -> GPU (attention, shared weights, output)
  Each layer's experts are ~0.3 GiB. With 12 GB of VRAM, about 7 GiB is left for experts after the
  other weights, the KV cache, the compute buffers and the Windows desktop. The default of 20 CPU
  layers is an ESTIMATE; tune it on the machine:
    - out-of-memory error at load  -> raise -CpuMoeLayers (e.g. 24)
    - nvidia-smi shows > 1 GiB free -> lower it by 2-3 at a time; each layer moved to the GPU is faster
  --fit (llama.cpp's automatic fitting) can't be used: it refuses to run when -ot is set.

  System RAM: the CPU-side experts (~6 GiB) plus the embedding rows Windows caches. 32 GB is plenty.
  -LoadMode dio reads weights with direct I/O, so the GPU-bound weights don't also stay in RAM
  (llama.cpp can't unmap them on Windows).

.EXAMPLE
  .\nvidia\launch-qwen.ps1
  .\nvidia\launch-qwen.ps1 -CpuMoeLayers 16 -Ctx 32768
  .\nvidia\launch-qwen.ps1 -Parallel 1                 # one client (e.g. Claude Code): keeps its prompt cache
  .\nvidia\launch-qwen.ps1 -Extra '--temp','0.6'
#>
param(
    [int]$Ctx = 16384,
    [int]$Port = 8080,
    # Number of layers (from the first) whose MoE experts stay in system RAM. 0 = all experts on the GPU.
    [int]$CpuMoeLayers = 20,
    [ValidateSet('dio', 'none', 'mmap')][string]$LoadMode = 'dio',
    # Server slots (-np). 0 = llama-server default (4). Use 1 for a single client such as Claude Code,
    # so background requests can't evict the main conversation from the prompt cache.
    [int]$Parallel = 0,
    # CPU threads for the CPU-side experts. 0 = llama.cpp default. Physical-core count is usually best.
    [int]$Threads = 0,
    # Host to listen on. Use 0.0.0.0 to reach the server from other machines on the LAN.
    [string]$ListenHost = '127.0.0.1',
    # Any other llama-server arguments.
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$model = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'
$part2 = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'
foreach ($f in $model, $part2) {
    if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f - run .\nvidia\download-models.ps1 -Only moe" }
}
$exe = Find-LlamaExe 'llama-server'

Show-Gpu

$serverArgs = @(
    '-m', $model,
    '-ngl', '99',                        # all layers on the GPU, except what the overrides below move off
    '-ot', 'per_layer_token_embd=CPU',   # keep the 10.7 GiB per-layer embedding table off the GPU
    '--load-mode', $LoadMode,
    '--lazy-mode', 'on',                 # embedding rows read on demand via their own mapping
    '-fa', 'on',                         # flash attention: needed for the quantized V cache, and faster on Ampere
    '-ctk', 'q8_0', '-ctv', 'q8_0',      # quantized KV cache: about half the memory of f16
    '--jinja',
    '--ctx-size', $Ctx,
    '--temp', '0.7', '--top-p', '0.95', '--top-k', '20', '--repeat-penalty', '1.0',
    '--host', $ListenHost, '--port', $Port
)
if ($CpuMoeLayers -gt 0) { $serverArgs += '--n-cpu-moe', $CpuMoeLayers }
if ($Parallel -gt 0) { $serverArgs += '-np', $Parallel }
if ($Threads -gt 0) { $serverArgs += '-t', $Threads }
$serverArgs += $Extra

Write-Host "Command: $exe $($serverArgs -join ' ')"
& $exe @serverArgs
if ($LASTEXITCODE -ne 0) { throw "llama-server exited with code $LASTEXITCODE" }

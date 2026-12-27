<#
.SYNOPSIS
  Start a local llama.cpp server on http://127.0.0.1:8080 for Claude Code sessions in this folder.

.PARAMETER Model
  qwen4   Qwen4-35B-A3B-Unbound (needs ~18 GiB RAM free + headroom; close Visual Studio/browsers)
  qwen27b Qwen3.8-27B IQ4_XS    (~15 GiB)
  qwen2b  Qwen3.5-2B Q4_0       (~2 GiB, fast but much weaker)

.PARAMETER Engram
  qwen4 only. Embedding ("engram") table precision: iq4nl (default, part 2 of the download) or q8
  (standalone Q8_0 table; get it with scripts\download-models.ps1 -Only engram-q8). Read lazily from
  disk either way, so q8 needs no extra GPU memory or RAM budget.

.EXAMPLE
  .\start-local-model.ps1                 # qwen4, 32K context
  .\start-local-model.ps1 -Backend sycl    # qwen4 on the SYCL build (slower)
  .\start-local-model.ps1 -Model qwen2b
  .\start-local-model.ps1 -Ctx 65536
  .\start-local-model.ps1 -Ctx 65536 -Engram q8
#>
param(
    [ValidateSet('qwen4', 'qwen27b', 'qwen2b')][string]$Model = 'qwen4',
    [int]$Ctx = 32768,
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'iq4nl',
    # qwen4 only: which llama.cpp build to run, see ..\intel\launch-qwen.ps1.
    [ValidateSet('vulkan', 'sycl')][string]$Backend = 'vulkan',
    # qwen4 only: prompt cache name, see ..\scripts\prompt-cache.ps1.
    [string]$PromptCache = '',
    [switch]$Force   # skip the free-RAM check
)
$ErrorActionPreference = 'Stop'
if ($Engram -ne 'iq4nl' -and $Model -ne 'qwen4') { throw "-Engram only applies to -Model qwen4" }
if ($PSBoundParameters.ContainsKey('Backend') -and $Model -ne 'qwen4') { throw "-Backend only applies to -Model qwen4" }
if ($PromptCache -and $Model -ne 'qwen4') { throw "-PromptCache only applies to -Model qwen4" }
$workspace = Split-Path -Parent $PSScriptRoot   # root of this repo (this script lives in claude-local\)

# Free RAM needed before starting: model + KV/compute buffers + ~2 GiB margin for Windows.
$needGiB = @{ qwen4 = 20; qwen27b = 18; qwen2b = 4 }[$Model]
$freeGiB = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableBytes / 1GB
if (-not $Force -and $freeGiB -lt $needGiB) {
    throw ("Only {0:N1} GiB RAM free; {1} needs about {2} GiB. Close Visual Studio, browsers, etc., " +
           "pick a smaller -Model, or use -Force at your own risk (the system may freeze).") -f $freeGiB, $Model, $needGiB
}
if (Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue) {
    throw 'Something is already listening on port 8080 (another llama-server?). Stop it first.'
}

# -np 1: one slot, so Claude Code's background requests can't evict the main conversation's cache.
switch ($Model) {
    'qwen4'   { & "$workspace\intel\launch-qwen.ps1" -Ctx $Ctx -Port 8080 -Parallel 1 -Engram $Engram -PromptCache $PromptCache -Backend $Backend }
    'qwen27b' { & "$workspace\intel\run.ps1" -Mode server -Model big   -Ctx $Ctx -Port 8080 }   # run.ps1 already uses -np 1
    'qwen2b'  { & "$workspace\intel\run.ps1" -Mode server -Model small -Ctx $Ctx -Port 8080 }
}

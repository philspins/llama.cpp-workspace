# Shared helpers for the NVIDIA (CUDA) llama.cpp scripts.
# Dot-source this file:  . "$PSScriptRoot\common.ps1"
# This folder does not depend on the rest of the repo: you can copy it to any machine on its own.

$ErrorActionPreference = 'Stop'

$ModelsDir = if ($env:LLAMA_MODELS_DIR) { $env:LLAMA_MODELS_DIR } else { 'C:\models' }
# Where install-llama.ps1 unpacks the prebuilt CUDA release (git-ignored).
$PrebuiltDir = Join-Path $PSScriptRoot 'bin'

# Runs a native program and throws on a non-zero exit code. Windows PowerShell 5.1
# turns a native tool's stderr (curl progress) into error records when output is
# redirected, which 'Stop' would make fatal, so relax it for the call.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw "$Exe exited with code $LASTEXITCODE" }
}

# Finds a llama.cpp program (e.g. 'llama-server'). Search order:
#   1. $env:LLAMA_CUDA_BIN            (any folder you choose)
#   2. nvidia\bin                      (prebuilt release, from install-llama.ps1)
#   3. <repo>\build\ReleaseCUDA\bin    (your own source build, if this folder sits in the repo)
function Find-LlamaExe([string]$Name) {
    $dirs = @(
        $env:LLAMA_CUDA_BIN,
        $PrebuiltDir,
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\ReleaseCUDA\bin')
    )
    foreach ($d in $dirs) {
        if (-not $d) { continue }
        $exe = Join-Path $d "$Name.exe"
        if (Test-Path -LiteralPath $exe) { return $exe }
    }
    throw "$Name.exe not found. Run .\nvidia\install-llama.ps1, or set `$env:LLAMA_CUDA_BIN. Checked: $(($dirs | Where-Object { $_ }) -join '; ')"
}

# Prints the GPU name, driver version and free VRAM (nvidia-smi comes with the driver).
function Show-Gpu {
    $smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $smi) { Write-Warning 'nvidia-smi.exe not found: is the NVIDIA driver installed?'; return }
    & $smi.Source --query-gpu=name,driver_version,memory.total,memory.used --format=csv
}

# Shared helpers for the NVIDIA (CUDA) llama.cpp scripts.
# Dot-source this file:  . "$PSScriptRoot\common.ps1"
# Models come from ..\scripts\download-models.ps1: copy nvidia\ and scripts\ together to another machine.

$ErrorActionPreference = 'Stop'

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\model-path.ps1')   # $ModelsDir, Get-ModelPath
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

# Where build-loyal.ps1 puts its build: nvidia\bin's release plus the model-side part of Loyal's patch.
$PatchedDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\patched\bin'

# First word of a build folder's VERSION.txt (the llama.cpp release, e.g. b13604), or ''.
function Get-BuildRef([string]$Dir) {
    $f = Join-Path $Dir 'VERSION.txt'
    if (Test-Path -LiteralPath $f) { ((Get-Content -LiteralPath $f -Raw).Trim() -split '\s+')[0] } else { '' }
}

# Finds a llama.cpp program (e.g. 'llama-server'). Search order:
#   1. $env:LLAMA_CUDA_BIN            (any folder you choose; set it to nvidia\bin to skip 2)
#   2. build\patched\bin              (from build-loyal.ps1: also runs Loyal 6GB), once check-patched.ps1
#                                     has passed and written CHECKED.txt there; until then only
#                                     launch-loyal.ps1 uses it (Get-LoyalExe)
#   3. nvidia\bin                      (prebuilt release, from install-llama.ps1)
#   4. <repo>\build\ReleaseCUDA\bin    (your own source build, if this folder sits in the repo)
function Find-LlamaExe([string]$Name) {
    $dirs = @(
        $env:LLAMA_CUDA_BIN,
        $(if (Test-Path -LiteralPath (Join-Path $PatchedDir 'CHECKED.txt')) { $PatchedDir }),
        $PrebuiltDir,
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\ReleaseCUDA\bin')
    )
    foreach ($d in $dirs) {
        if (-not $d) { continue }
        $exe = Join-Path $d "$Name.exe"
        if (Test-Path -LiteralPath $exe) {
            if ($d -eq $PatchedDir -and -not $env:LLAMA_CUDA_BIN) {
                $patchedRef = Get-BuildRef $PatchedDir
                $prebuiltRef = Get-BuildRef $PrebuiltDir
                if ($prebuiltRef -and $patchedRef -ne $prebuiltRef) {
                    Write-Warning "build\patched is llama.cpp $patchedRef but nvidia\bin is $prebuiltRef. Run .\nvidia\build-loyal.ps1 again to rebuild it at $prebuiltRef."
                }
            }
            return $exe
        }
    }
    throw "$Name.exe not found. Run .\nvidia\install-llama.ps1, or set `$env:LLAMA_CUDA_BIN. Checked: $(($dirs | Where-Object { $_ }) -join '; ')"
}

# llama-server for Loyal: Find-LlamaExe's choice when it has Loyal's patch, else build\patched\bin
# (checked or not), else $null.
function Get-LoyalExe {
    $exe = Find-LlamaExe 'llama-server'
    if (Test-LoyalBuild $exe) { return $exe }
    $patched = Join-Path $PatchedDir 'llama-server.exe'
    if ((Test-Path -LiteralPath $patched) -and (Test-LoyalBuild $patched)) { return $patched }
    $null
}

# True when $Exe comes from a build with Loyal's explicit-post patch (build-loyal.ps1 notes it in VERSION.txt).
function Test-LoyalBuild([string]$Exe) {
    $f = Join-Path (Split-Path -Parent $Exe) 'VERSION.txt'
    (Test-Path -LiteralPath $f) -and ((Get-Content -LiteralPath $f -Raw) -match 'explicit-post')
}

# Prints the GPU name, driver version and free VRAM (nvidia-smi comes with the driver).
function Show-Gpu {
    $smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $smi) { Write-Warning 'nvidia-smi.exe not found: is the NVIDIA driver installed?'; return }
    & $smi.Source --query-gpu=name,driver_version,memory.total,memory.used --format=csv
}

# llama-server arguments for the launchers' -PromptCache, -CacheDiskMiB and -CacheRamMiB. All models share
# prompt-cache\auto: llama-server only reads the files that fit its model, and the size limit counts all of them.
function Get-PromptCacheArgs([string]$Name, [int]$DiskMiB, [int]$RamMiB) {
    $cacheDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'prompt-cache'
    if ($Name) {
        New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
        '--slot-save-path', $cacheDir
    }
    if ($RamMiB -gt 0) { '--cache-ram', $RamMiB }
    if ($DiskMiB -gt 0) {
        $autoDir = Join-Path $cacheDir 'auto'
        New-Item -ItemType Directory -Force -Path $autoDir | Out-Null
        # Similarity 0: otherwise a session that shares over half its prompt overwrites the one in the slot (llama.cpp PR 35898).
        '--cache-disk', $autoDir, '--cache-disk-max-size', $DiskMiB, '--slot-prompt-similarity', '0'
    }
}

# Loads a saved prompt (scripts\prompt-cache.ps1) from a second process once the server on $Port is up.
function Start-PromptCacheRestore([string]$Name, [int]$Port) {
    $root = Split-Path -Parent $PSScriptRoot
    if (-not (Test-Path -LiteralPath (Join-Path $root "prompt-cache\$Name.json"))) {
        Write-Host "Prompt cache '$Name' is empty. Fill it with .\scripts\prompt-cache.ps1 learn (or save) -Name $Name."
        return
    }
    $script = Join-Path $root 'scripts\prompt-cache.ps1'
    Start-Process powershell.exe -NoNewWindow -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"",
        'restore', '-Name', $Name, '-Server', "http://127.0.0.1:$Port", '-WaitSec', '600'
}

# Learns and loads the shared part of new sessions by itself (prompt-cache.ps1 watch) until the router on $Port stops.
function Start-PromptCacheWatch([string]$Name, [int]$Port, [string]$Model) {
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\prompt-cache.ps1'
    Start-Process powershell.exe -NoNewWindow -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"",
        'watch', '-Name', $Name, '-Server', "http://127.0.0.1:$Port", '-WaitSec', '600', '-Model', $Model
}

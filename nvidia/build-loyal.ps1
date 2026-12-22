<#
.SYNOPSIS
  Build the patched llama-server that Loyal 6GB needs, into build\loyal\ at the workspace root.

.DESCRIPTION
  Loyal 6GB stores its ternary (TQ1_0) weights in a rotated basis. Stock llama.cpp has no CUDA kernels
  for TQ1_0 and does not know its "explicit-post" rotation mode, so the publisher pins a llama.cpp
  commit and a patch (runtime/ in LoyalAI/loyal-6gb). This script:
    1. downloads the pinned commit id and the patch from the model repo,
    2. fetches that commit of ggml-org/llama.cpp into build\loyal\src (shallow),
    3. applies the patch (skipped if it is already applied),
    4. builds llama-server with CUDA for this GPU, and copies it with its DLLs to build\loyal\bin.
  launch-loyal.ps1 looks for build\loyal\bin\llama-server.exe.

  Needs (one-time installs, about 5 GB):
    - Visual Studio 2022 or its Build Tools, with "Desktop development with C++" (has CMake)
    - the CUDA Toolkit 12.x, installed after Visual Studio so it adds its Visual Studio integration:
        winget install -e --id Nvidia.CUDA --version 12.9
  The build takes 10-30 minutes and uses all CPU cores: don't run it while benchmarks run.

.EXAMPLE
  .\nvidia\build-loyal.ps1
  .\nvidia\build-loyal.ps1 -Clean        # delete build\loyal first
#>
param(
    [switch]$Clean,
    # GPU architecture for the CUDA kernels. 86 = RTX 30 series (3080 Ti). "native" = the GPU in this computer.
    [string]$CudaArch = '86'
)

. "$PSScriptRoot\common.ps1"

$root = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\loyal'
$src = Join-Path $root 'src'
$bin = Join-Path $root 'bin'
$repoUrl = 'https://huggingface.co/LoyalAI/loyal-6gb/resolve/main/runtime'

if ($Clean -and (Test-Path -LiteralPath $root)) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path $root | Out-Null

# --- tools ---
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) { throw 'Visual Studio Installer not found. Install Visual Studio 2022 Build Tools with "Desktop development with C++".' }
$vs = & $vswhere -latest -version '[17.0,18.0)' -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'No Visual Studio 2022 with the C++ tools. Add "Desktop development with C++" in the Visual Studio Installer.' }
$cmake = (Get-Command cmake.exe -ErrorAction SilentlyContinue).Source
if (-not $cmake) {
    $cmake = Get-ChildItem -Path (& $vswhere -products * -property installationPath) -Filter cmake.exe -Recurse -ErrorAction SilentlyContinue |
             Where-Object FullName -like '*CMake\bin\cmake.exe' | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $cmake) { throw 'CMake not found. Add "C++ CMake tools for Windows" in the Visual Studio Installer.' }
$cudaRoot = $env:CUDA_PATH
if (-not $cudaRoot) {
    $cudaRoot = Get-ChildItem 'C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA' -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $cudaRoot -or -not (Test-Path -LiteralPath (Join-Path $cudaRoot 'bin\nvcc.exe'))) {
    throw "CUDA Toolkit not found. Install it (after Visual Studio), then open a new PowerShell:`n  winget install -e --id Nvidia.CUDA --version 12.9"
}
Write-Host "Visual Studio: $vs"
Write-Host "CMake:         $cmake"
Write-Host "CUDA Toolkit:  $cudaRoot"

# Runs git and returns its output, or $null when it fails (stderr is not an error here).
function Get-GitOutput([string[]]$Arguments) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $o = & git @Arguments 2>$null } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -eq 0) { if ($null -eq $o) { '' } else { "$o".Trim() } } else { $null }
}

# --- source ---
$commitFile = Join-Path $root 'llama-cpp-base-commit.txt'
$patch = Join-Path $root 'llama-cpp-explicit-post.patch'
Invoke-Native curl.exe @('-L', '--fail', '-sS', '-o', $commitFile, "$repoUrl/llama-cpp-base-commit.txt")
Invoke-Native curl.exe @('-L', '--fail', '-sS', '-o', $patch, "$repoUrl/llama-cpp-explicit-post.patch")
$commit = (Get-Content -LiteralPath $commitFile -Raw).Trim()
if ($commit -notmatch '^[0-9a-f]{40}$') { throw "Unexpected commit id in ${commitFile}: $commit" }

if (-not (Test-Path -LiteralPath (Join-Path $src '.git'))) {
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    Invoke-Native git @('-C', $src, 'init', '-q')
    Invoke-Native git @('-C', $src, 'remote', 'add', 'origin', 'https://github.com/ggml-org/llama.cpp')
}
$head = Get-GitOutput @('-C', $src, 'rev-parse', '-q', '--verify', 'HEAD')
if ($head -ne $commit) {
    Write-Host "Fetching llama.cpp $commit ..."
    Invoke-Native git @('-C', $src, 'fetch', '-q', '--depth', '1', 'origin', $commit)
    Invoke-Native git @('-C', $src, 'checkout', '-q', '--force', 'FETCH_HEAD')
}
# Already applied when the reverse applies cleanly.
if ($null -ne (Get-GitOutput @('-C', $src, 'apply', '--reverse', '--check', $patch))) {
    Write-Host 'Patch already applied.'
} else {
    Invoke-Native git @('-C', $src, 'apply', $patch)
    Write-Host 'Patch applied.'
}

# --- build ---
$buildDir = Join-Path $src 'build'
Invoke-Native $cmake @('-S', $src, '-B', $buildDir, '-G', 'Visual Studio 17 2022', '-A', 'x64',
                       '-DGGML_CUDA=ON', "-DCMAKE_CUDA_ARCHITECTURES=$CudaArch", '-DLLAMA_OPENSSL=OFF',
                       '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF', "-DCUDAToolkit_ROOT=$cudaRoot")
Invoke-Native $cmake @('--build', $buildDir, '--config', 'Release', '--target', 'llama-server', '--parallel')

$out = Join-Path $buildDir 'bin\Release'
if (-not (Test-Path -LiteralPath (Join-Path $out 'llama-server.exe'))) { throw "llama-server.exe not found in $out" }
New-Item -ItemType Directory -Force -Path $bin | Out-Null
Copy-Item -Path (Join-Path $out '*') -Include *.exe, *.dll -Destination $bin -Force
# The CUDA runtime DLLs, so the server runs without the toolkit on PATH.
Copy-Item -Path (Join-Path $cudaRoot 'bin\*') -Include cudart64_*.dll, cublas64_*.dll, cublasLt64_*.dll -Destination $bin -Force
Set-Content -LiteralPath (Join-Path $bin 'VERSION.txt') -Value "llama.cpp $commit + LoyalAI explicit-post patch, CUDA arch $CudaArch" -Encoding ascii
Write-Host "Built: $(Join-Path $bin 'llama-server.exe')"

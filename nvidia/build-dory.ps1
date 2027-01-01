<#
.SYNOPSIS
  Build llama-server with Dory 2.0 support (arch "dory2") in build\dory\bin at the workspace root.

.DESCRIPTION
  No llama.cpp release can load Dory 2.0 yet: support is in the open PR ggml-org/llama.cpp 32766 by an NVIDIA
  developer. This builds the pinned commit of that PR from source with CUDA. nvidia\bin and build\patched stay as
  they are. The PR also changes ggml and the CUDA kernels, so swapping llama.dll alone (build-loyal.ps1) is not enough.
  Needs Visual Studio 2022 with the C++ and CMake tools, and the CUDA toolkit. Once the PR is in a release,
  this script is no longer needed.

.EXAMPLE
  .\nvidia\build-dory.ps1
  .\nvidia\build-dory.ps1 -Clean
#>
param(
    [string]$Commit = '98738892f86939ae07284cf42bee617f5e3fa748',
    # CUDA compute capability: 86 = RTX 30 series. 'native' = the GPU in this PC.
    [string]$CudaArch = '86',
    [switch]$Clean
)

. "$PSScriptRoot\common.ps1"

$root = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\dory'
$src = Join-Path $root 'src'; $build = Join-Path $root 'cmake'; $bin = Join-Path $root 'bin'
if ($Clean -and (Test-Path -LiteralPath $root)) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path $src | Out-Null

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -version '[17.0,18.0)' -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'No Visual Studio 2022 with the C++ tools.' }
$tools = foreach ($n in 'cmake.exe', 'ninja.exe') {
    $t = & $vswhere -products * -property installationPath | ForEach-Object { Get-ChildItem "$_\Common7\IDE\CommonExtensions\Microsoft\CMake" -Filter $n -Recurse -ErrorAction SilentlyContinue } | Select-Object -First 1 -ExpandProperty FullName
    if (-not $t) { throw "$n not found. Add 'C++ CMake tools for Windows' in the Visual Studio Installer." }
    $t
}
$cmake, $ninja = $tools

if (-not (Test-Path -LiteralPath (Join-Path $src '.git'))) {
    Invoke-Native git @('-C', $src, 'init', '-q')
    Invoke-Native git @('-C', $src, 'remote', 'add', 'origin', 'https://github.com/ggml-org/llama.cpp')
}
Invoke-Native git @('-C', $src, 'fetch', '-q', '--depth', '1', 'origin', $Commit)
Invoke-Native git @('-C', $src, 'checkout', '-q', '--force', $Commit)

# Take the compiler settings of the x64 command prompt.
& cmd.exe /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul 2>&1 && set" | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item -LiteralPath "env:$($Matches[1])" -Value $Matches[2] } }

Invoke-Native $cmake @('-S', $src, '-B', $build, '-G', 'Ninja', "-DCMAKE_MAKE_PROGRAM=$ninja", '-DCMAKE_BUILD_TYPE=Release',
                       '-DGGML_CUDA=ON', "-DCMAKE_CUDA_ARCHITECTURES=$CudaArch", '-DLLAMA_OPENSSL=OFF', '-DLLAMA_BUILD_UI=OFF', '-DLLAMA_USE_PREBUILT_UI=OFF',
                       '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF')
Invoke-Native $cmake @('--build', $build, '--target', 'llama-server', 'llama-bench', 'llama-perplexity')

if (Test-Path -LiteralPath $bin) { Remove-Item -LiteralPath $bin -Recurse -Force }
New-Item -ItemType Directory -Force -Path $bin | Out-Null
Copy-Item -Path (Join-Path $build 'bin\*') -Include '*.exe', '*.dll' -Destination $bin
Set-Content -LiteralPath (Join-Path $bin 'VERSION.txt') -Encoding ascii -Value "dory2 PR 32766 at $Commit, MSVC build, $(Get-Date -Format s)"
Write-Host "Built: $(Join-Path $bin 'llama-server.exe')"

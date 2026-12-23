<#
.SYNOPSIS
  Make a copy of the llama.cpp release in nvidia\bin that also runs Loyal 6GB, in build\patched\bin
  at the workspace root: the release's own programs and kernels, with llama.dll rebuilt from the
  same release plus the part of Loyal's patch that release lacks.

.DESCRIPTION
  Loyal 6GB stores its ternary (TQ1_0) weights in a rotated basis with an "explicit-post" sign mode.
  The publisher pins an older llama.cpp commit (2026-11-30) and a patch (runtime/ in LoyalAI/loyal-6gb).
  Their patch has two halves:
    - CUDA kernels for TQ1_0. llama.cpp has had its own since 2026-12-18 (#31512), and this half no
      longer applies to newer releases. Left out.
    - the explicit-post sign mode (src/llama-model.*, llama-graph.cpp, llama-context.cpp). Still
      missing upstream; it only acts on models that ask for it. Applied.
  All of the second half lives in llama.dll. The release loads its CPU and CUDA code as separate
  plugins (ggml-cpu-*.dll, ggml-cuda.dll), so llama.dll can be swapped on its own. That keeps the
  release's kernels: a full MSVC build of the same release ran Qwen4 4-8% slower than the release,
  which is built with Clang.
  This script:
    1. reads the release of nvidia\bin (VERSION.txt, e.g. b13604),
    2. fetches that tag of ggml-org/llama.cpp into build\patched\src (shallow),
    3. downloads Loyal's patch and applies its model-side half (skipped if already applied),
    4. builds llama.dll (no CUDA needed: the backends are plugins),
    5. copies nvidia\bin to build\patched\bin and puts the new llama.dll in it.
  launch-loyal.ps1 uses it right away. The other launchers (and serve-models.ps1) switch to it once
  .\nvidia\check-patched.ps1 has passed and written build\patched\bin\CHECKED.txt (see Find-LlamaExe
  in common.ps1; $env:LLAMA_CUDA_BIN overrides both). Running this script again removes that file.
  After updating nvidia\bin to a new release, run this script again.

  Needs Visual Studio 2022 or its Build Tools, with "Desktop development with C++" (has CMake).
  The build takes a few minutes.

.EXAMPLE
  .\nvidia\build-loyal.ps1
  .\nvidia\build-loyal.ps1 -Clean          # delete build\patched first
#>
param(
    [switch]$Clean
)

. "$PSScriptRoot\common.ps1"

$root = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\patched'
$src = Join-Path $root 'src'
$bin = Join-Path $root 'bin'
$patchUrl = 'https://huggingface.co/LoyalAI/loyal-6gb/resolve/main/runtime/llama-cpp-explicit-post.patch'

foreach ($f in 'llama-server.exe', 'llama.dll', 'ggml-base.dll', 'VERSION.txt') {
    if (-not (Test-Path -LiteralPath (Join-Path $PrebuiltDir $f))) { throw "No $f in $PrebuiltDir. Run .\nvidia\install-llama.ps1 first." }
}
$Ref = Get-BuildRef $PrebuiltDir
if ($Ref -notmatch '^b\d+$') { throw "Unexpected release tag '$Ref' in $PrebuiltDir\VERSION.txt (expected something like b13604)." }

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
Write-Host "llama.cpp:     $Ref (from $PrebuiltDir)"
Write-Host "Visual Studio: $vs"
Write-Host "CMake:         $cmake"

# Runs git and returns its output, or $null when it fails (stderr is not an error here).
function Get-GitOutput([string[]]$Arguments) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $o = & git @Arguments 2>$null } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -eq 0) { if ($null -eq $o) { '' } else { "$o".Trim() } } else { $null }
}

# --- source ---
if (-not (Test-Path -LiteralPath (Join-Path $src '.git'))) {
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    Invoke-Native git @('-C', $src, 'init', '-q')
    Invoke-Native git @('-C', $src, 'remote', 'add', 'origin', 'https://github.com/ggml-org/llama.cpp')
}
$tagCommit = Get-GitOutput @('-C', $src, 'rev-parse', '-q', '--verify', "refs/tags/$Ref^{commit}")
$head = Get-GitOutput @('-C', $src, 'rev-parse', '-q', '--verify', 'HEAD')
if (-not $tagCommit -or $head -ne $tagCommit) {
    Write-Host "Fetching llama.cpp $Ref ..."
    Invoke-Native git @('-C', $src, 'fetch', '-q', '--depth', '1', 'origin', "refs/tags/${Ref}:refs/tags/$Ref")
    Invoke-Native git @('-C', $src, 'checkout', '-q', '--force', "refs/tags/$Ref")
}

# Loyal's patch without its ggml/ (CUDA kernel) files.
$fullPatch = Join-Path $root 'llama-cpp-explicit-post.patch'
$patch = Join-Path $root 'loyal-model-side.patch'
Invoke-Native curl.exe @('-L', '--fail', '-sS', '-o', $fullPatch, $patchUrl)
$parts = [regex]::Split([IO.File]::ReadAllText($fullPatch), '(?m)^(?=diff --git )')
$kept = @($parts | Where-Object { $_ -like 'diff --git*' -and $_ -notlike 'diff --git a/ggml/*' })
if ($kept.Count -eq 0) { throw "No model-side changes found in $fullPatch." }
$odd = @($kept | Where-Object { $_ -notlike 'diff --git a/src/*' -and $_ -notlike 'diff --git a/conversion/*' })
if ($odd) { throw "The patch now also changes $((($odd | ForEach-Object { ($_ -split ' ')[2] }) -join ', ')); swapping llama.dll alone may not be enough. Check the patch." }
[IO.File]::WriteAllText($patch, ($kept -join ''), (New-Object Text.UTF8Encoding $false))
Write-Host "Patch: $($kept.Count) of $(@($parts | Where-Object { $_ -like 'diff --git*' }).Count) files ($((($kept | ForEach-Object { ($_ -split ' ')[2] -replace '^a/', '' }) -join ', ')))"
# Already applied when the reverse applies cleanly.
if ($null -ne (Get-GitOutput @('-C', $src, 'apply', '--reverse', '--check', $patch))) {
    Write-Host 'Patch already applied.'
} else {
    Invoke-Native git @('-C', $src, 'apply', $patch)
    Write-Host 'Patch applied.'
}

# --- build llama.dll ---
# Backends as plugins, as in the release, so llama.dll has no CPU or CUDA code of its own.
$buildDir = Join-Path $src 'build-llama'
Invoke-Native $cmake @('-S', $src, '-B', $buildDir, '-G', 'Visual Studio 17 2022', '-A', 'x64', "-DCMAKE_GENERATOR_INSTANCE=$vs",
                       '-DGGML_BACKEND_DL=ON', '-DGGML_NATIVE=OFF', '-DGGML_CPU=OFF', '-DGGML_CUDA=OFF',
                       '-DLLAMA_OPENSSL=OFF', '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF')
Invoke-Native $cmake @('--build', $buildDir, '--config', 'Release', '--target', 'llama', '--parallel')
$dll = Join-Path $buildDir 'bin\Release\llama.dll'
if (-not (Test-Path -LiteralPath $dll)) { throw "llama.dll not found in $(Split-Path -Parent $dll)" }

# --- assemble: the release, with the new llama.dll ---
if (Test-Path -LiteralPath $bin) { Remove-Item -LiteralPath $bin -Recurse -Force }   # also removes CHECKED.txt
Copy-Item -LiteralPath $PrebuiltDir -Destination $bin -Recurse
Copy-Item -LiteralPath $dll -Destination (Join-Path $bin 'llama.dll') -Force
Set-Content -LiteralPath (Join-Path $bin 'VERSION.txt') -Encoding ascii `
            -Value "$Ref release + llama.dll with Loyal explicit-post (model side), built $(Get-Date -Format s)"
Write-Host "Built: $(Join-Path $bin 'llama-server.exe')"
Write-Host 'launch-loyal.ps1 uses this build now. Check it with .\nvidia\check-patched.ps1; when that passes, the other launchers use it too.'
foreach ($old in (Join-Path $root 'bin-msvc'), (Join-Path $src 'build')) {
    if (Test-Path -LiteralPath $old) { Write-Host "$old is from an earlier full build and no longer used; delete it to free the space." }
}

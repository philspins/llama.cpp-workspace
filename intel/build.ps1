<#
.SYNOPSIS
  Configure and build llama.cpp for one backend on Windows + Intel hardware.

.EXAMPLE
  .\intel\build.ps1 -Backend sycl        # Arc iGPU via oneAPI SYCL
  .\intel\build.ps1 -Backend openvino    # Arc iGPU / NPU / CPU via OpenVINO
  .\intel\build.ps1 -Backend vulkan      # Arc iGPU via Vulkan (needs Vulkan SDK)
  .\intel\build.ps1 -Backend cpu         # plain CPU build (reference)
#>
param(
    [Parameter(Mandatory = $true)][ValidateSet('sycl', 'openvino', 'vulkan', 'cpu')][string]$Backend,
    [switch]$Clean,
    # SYCL ahead-of-time target. 'arl-h' = Arrow Lake-H (Arc 140T/130T). Use '' for JIT
    # (portable, but the first run spends many minutes JIT-compiling every kernel).
    [string]$SyclArch = 'arl-h',
    [string]$VcpkgRoot = $(if ($env:VCPKG_ROOT) { $env:VCPKG_ROOT } else { 'C:\vcpkg' })
)

. "$PSScriptRoot\common.ps1"

$buildDir = Get-BuildDir $Backend
if ($Clean -and (Test-Path $buildDir)) { Remove-Item -Recurse -Force -LiteralPath $buildDir }

# Common options: Release, Ninja, shared libs, no tests/examples we don't need.
$cmakeArgs = @('-S', $RepoRoot, '-B', $buildDir, '-G', 'Ninja',
               '-DCMAKE_BUILD_TYPE=Release', '-DLLAMA_BUILD_TESTS=OFF')

switch ($Backend) {
    'sycl' {
        # oneAPI setvars also initialises the MSVC environment.
        Use-OneApiEnv
        $cmakeArgs += '-DGGML_SYCL=ON', '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=icx',
                      '-DGGML_SYCL_F16=ON', '-DBUILD_SHARED_LIBS=ON'
        if ($SyclArch) { $cmakeArgs += "-DGGML_SYCL_DEVICE_ARCH=$SyclArch" }
    }
    'openvino' {
        Use-VsEnv
        Use-OpenVinoEnv
        $toolchain = Join-Path $VcpkgRoot 'scripts\buildsystems\vcpkg.cmake'
        if (-not (Test-Path $toolchain)) { throw "vcpkg toolchain not found at $toolchain (needed for OpenCL). See SETUP-INTEL.md." }
        # Pin vcpkg's OpenCL: if the oneAPI environment is also loaded, CMake otherwise picks
        # oneAPI's OpenCL, which lacks CL/cl2.hpp that OpenVINO's GPU headers include.
        $vcpkgInstalled = Join-Path $VcpkgRoot 'installed\x64-windows'
        $cmakeArgs += '-DGGML_OPENVINO=ON', "-DCMAKE_TOOLCHAIN_FILE=$toolchain",
                      "-DOpenCL_INCLUDE_DIR=$vcpkgInstalled\include", "-DOpenCL_LIBRARY=$vcpkgInstalled\lib\OpenCL.lib",
                      '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=cl'
    }
    'vulkan' {
        Use-VsEnv
        if (-not $env:VULKAN_SDK) { throw 'VULKAN_SDK is not set. Install the LunarG Vulkan SDK (winget install KhronosGroup.VulkanSDK) and open a new shell.' }
        $cmakeArgs += '-DGGML_VULKAN=ON', '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=cl'
    }
    'cpu' {
        Use-VsEnv
        $cmakeArgs += '-DCMAKE_C_COMPILER=cl', '-DCMAKE_CXX_COMPILER=cl'
    }
}

Write-Host "Configuring $Backend -> $buildDir"
Invoke-Native cmake $cmakeArgs

Write-Host "Building $Backend"
Invoke-Native cmake @('--build', $buildDir, '--config', 'Release', '--parallel')

Write-Host "Done. Binaries: $buildDir\bin"

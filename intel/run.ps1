<#
.SYNOPSIS
  Run llama.cpp (server, interactive CLI, or benchmark) on the Intel Arc iGPU or NPU.

.PARAMETER Mode     server | cli | bench
.PARAMETER Model    big (Qwen3.8-27B), small (Qwen3.5-2B), or a path to any .gguf
.PARAMETER Backend  sycl (Arc GPU, default) | openvino (GPU/NPU/CPU via -Device) | cpu
.PARAMETER Device   OpenVINO device: GPU | NPU | CPU (ignored for sycl)

.EXAMPLE
  .\intel\run.ps1                                   # 27B server on the Arc GPU (SYCL), port 9000
  .\intel\run.ps1 -Mode cli -Model small            # chat with the 2B model in the terminal
  .\intel\run.ps1 -Mode cli -Model small -Backend openvino -Device NPU
  .\intel\run.ps1 -Mode bench -Model small -Backend openvino -Device GPU
#>
param(
    [ValidateSet('server', 'cli', 'bench')][string]$Mode = 'server',
    [string]$Model = 'big',
    [ValidateSet('sycl', 'openvino', 'vulkan', 'cpu')][string]$Backend = 'sycl',
    [ValidateSet('GPU', 'NPU', 'CPU')][string]$Device = 'GPU',
    [int]$Ctx = 0,
    [int]$Port = 9000,
    [string[]]$Extra = @()
)

. "$PSScriptRoot\common.ps1"

$modelPath = switch ($Model) {
    'big'   { Join-Path $ModelsDir 'Qwen3.8-27B-UD-IQ4_XS.gguf' }
    'small' { Join-Path $ModelsDir 'Qwen3.5-2B-Q4_0.gguf' }
    default { $Model }
}
if (-not (Test-Path -LiteralPath $modelPath)) { throw "Model not found: $modelPath (run .\scripts\download-models.ps1 -Only dense,small)" }

$binDir = Join-Path (Get-BuildDir $Backend) 'bin'
$exeName = @{ server = 'llama-server.exe'; cli = 'llama-cli.exe'; bench = 'llama-bench.exe' }[$Mode]
$exe = Join-Path $binDir $exeName
if (-not (Test-Path -LiteralPath $exe)) { throw "$exe not found (run .\intel\build.ps1 -Backend $Backend)" }

Use-BackendRuntime $Backend

# Context defaults: NPU needs a small static context; 27B on a 16 GB iGPU gets 8K.
if ($Ctx -le 0) {
    $Ctx = if ($Backend -eq 'openvino' -and $Device -eq 'NPU') { 1024 } elseif ($Model -eq 'big') { 8192 } else { 16384 }
}

$cliArgs = @('-m', $modelPath)
switch ($Backend) {
    'sycl' {
        # Only expose the Level Zero GPU so SYCL doesn't also try the CPU/OpenCL devices.
        $env:ONEAPI_DEVICE_SELECTOR = 'level_zero:0'
        $cliArgs += '-ngl', '99'
    }
    'vulkan' { $cliArgs += '-ngl', '99' }
    'openvino' {
        $env:GGML_OPENVINO_DEVICE = $Device
        # NOTE: GGML_OPENVINO_STATEFUL_EXECUTION (still in docs/backend/OPENVINO.md) is deprecated
        # in current upstream; stateless execution is the default, so it is not set here.
        # NOTE: as of upstream 2ed8d09 the OpenVINO backend cannot run Qwen3.5/3.8 (hybrid
        # Gated-DeltaNet) models; use it for e.g. Llama/Qwen2.5/Qwen3 models. See SETUP-INTEL.md.
        # Compiled-model cache speeds up later starts (not supported on NPU).
        if ($Device -ne 'NPU') { $env:GGML_OPENVINO_CACHE_DIR = Join-Path $RepoRoot 'build\ov_cache' }
        $cliArgs += '-ngl', '99'
    }
}

switch ($Mode) {
    'server' { $cliArgs += '-c', $Ctx, '--port', $Port, '-np', '1', '--jinja' }
    'cli'    { $cliArgs += '-c', $Ctx, '--jinja' }
    'bench'  {
        $cliArgs = @('-m', $modelPath, '-p', '512', '-n', '128', '-r', '3')
        if ($Backend -ne 'cpu') { $cliArgs += '-ngl', '99' }
        if ($Backend -eq 'openvino') { $cliArgs += '-fa', '1' }   # required by the OpenVINO backend
    }
}
$cliArgs += $Extra

Write-Host "Backend: $Backend$(if ($Backend -eq 'openvino') { " ($Device)" })"
Write-Host "Model:   $modelPath"
Write-Host "Command: $exe $($cliArgs -join ' ')"
& $exe @cliArgs
if ($LASTEXITCODE -ne 0) { throw "$exeName exited with code $LASTEXITCODE" }

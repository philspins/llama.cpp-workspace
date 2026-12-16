# Starts llama-server with Qwen3.8-27B on the Intel Arc 140T GPU (SYCL backend), port 9000.
# Thin wrapper kept for backwards compatibility; see intel\SETUP-INTEL.md and intel\run.ps1 for
# all options, e.g.:
#   .\intel\init-llama.ps1 -Model small                                   # Qwen3.5-2B instead
#   .\intel\init-llama.ps1 -Model C:\models\other.gguf -Ctx 4096
#   .\intel\init-llama.ps1 -Backend openvino -Device NPU -Model small      # run on the NPU
param(
    [string]$Model = 'big',
    [ValidateSet('sycl', 'openvino', 'vulkan', 'cpu')][string]$Backend = 'sycl',
    [ValidateSet('GPU', 'NPU', 'CPU')][string]$Device = 'GPU',
    [int]$Ctx = 0,
    [int]$Port = 9000
)

& (Join-Path $PSScriptRoot 'run.ps1') -Mode server -Model $Model -Backend $Backend -Device $Device -Ctx $Ctx -Port $Port

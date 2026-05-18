$serverExe = Join-Path $PSScriptRoot "build\ReleaseSYCL\bin\llama-server.exe"
# $modelPath = "C:\models\Qwen2.5-Coder-0.5B-Instruct-Q8_0.gguf"
$modelPath = "C:\models\DeepSeek-Coder-V2-Lite-Instruct-Q6_K.gguf"
$serverPort = 9000
$contextSize = 16384
$parallelSlots = 1
$batchSize = 512
$ubatchSize = 256
$cacheRam = 4096

if (-not (Test-Path -LiteralPath $serverExe)) {
    throw "llama-server not found at: $serverExe"
}

if (-not (Test-Path -LiteralPath $modelPath)) {
    throw "Model file not found at: $modelPath"
}

Write-Host "Launching llama-server..."
Write-Host "Server: $serverExe"
Write-Host "Model:  $modelPath"
Write-Host "Backend: SYCL"
Write-Host "Port:   $serverPort"
Write-Host "Ctx:    $contextSize"
Write-Host "Slots:  $parallelSlots"
Write-Host "Batch:  $batchSize"
Write-Host "UBatch: $ubatchSize"
Write-Host "Cache:  $cacheRam"

& $serverExe -m $modelPath --port $serverPort -c $contextSize -np $parallelSlots -b $batchSize -ub $ubatchSize --cache-ram $cacheRam --kv-unified

if ($LASTEXITCODE -ne 0) {
    throw "llama-server exited with code $LASTEXITCODE"
}

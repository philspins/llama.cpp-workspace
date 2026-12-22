# Run llama-server with the tuned eval config, and start it again if it stops.
# Stop: stop this script, then Get-Process llama-server | Stop-Process.
param([int]$Parallel = 1)
$ws = Split-Path $PSScriptRoot -Parent
$log = Join-Path $PSScriptRoot 'work\server.log'
$model = 'C:\models\Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf'
$cmd = "powershell -NoProfile -File `"$ws\nvidia\launch-qwen.ps1`" -ListenHost 127.0.0.1 -MoeCacheFit -Spec mtp -SpecDraftMax 2 -Parallel $Parallel -ModelPath `"$model`""
while ($true) {
    cmd /c "echo === %DATE% %TIME% start np $Parallel >> `"$log`""
    cmd /c "$cmd >> `"$log`" 2>&1"
    cmd /c "echo === %DATE% %TIME% server stopped, restart in 10 s >> `"$log`""
    Start-Sleep 10
}

# Run llama-server with the tuned eval config, and start it again if it stops.
# Stop: stop this script, then Get-Process llama-server | Stop-Process.
param([int]$Parallel = 1)
$ws = Split-Path $PSScriptRoot -Parent
$log = Join-Path $PSScriptRoot 'work\server.log'
. "$ws\scripts\model-path.ps1"; $model = Get-ModelPath 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf'
# Server defaults = Qwen4 thinking-mode sampling from the model card (later --temp wins over the script's 0.7).
$cmd = "powershell -NoProfile -Command `"& '$ws\nvidia\launch-qwen.ps1' -ListenHost 127.0.0.1 -MoeCacheFit -Spec mtp -SpecDraftMax 2 -Parallel $Parallel -ModelPath '$model' -Extra '--temp','1.0','--min-p','0.0','--presence-penalty','0.0'`""
while ($true) {
    cmd /c "echo === %DATE% %TIME% start np $Parallel >> `"$log`""
    cmd /c "$cmd >> `"$log`" 2>&1"
    cmd /c "echo === %DATE% %TIME% server stopped, restart in 10 s >> `"$log`""
    Start-Sleep 10
}

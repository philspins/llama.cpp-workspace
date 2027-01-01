# Full evaluation of Dory 2.0, one step after the other: speed at 1 to 4 loops, quality at 2 and 4 loops, recall. Run again to continue.
$env:LLAMA_CUDA_BIN = "$PSScriptRoot\..\..\build\dory\bin"
$ps = 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'
function Step([string]$Script, [string[]]$A) { & $ps[0] $ps[1..4] "$PSScriptRoot\$Script" @A }
Step 'speed-dory.ps1'
foreach ($k in 2, 4) { Step 'quality-parallel.ps1' '-Name', "dory-k$k", '-Settings', "Loops=$k" }
Step 'quality.ps1' '-Names', 'dory-k2,dory-k4', '-Parts', 'longctx'

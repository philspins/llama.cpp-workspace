# Speed of Dory 2.0 at 1 to 4 loops, with the same texts and rounds as the other models (stage1.ps1). Finished rows are skipped on a rerun.
param([string]$Loops = '1,2,3,4', [int]$Ctx = 131072)
$env:LLAMA_CUDA_BIN = "$PSScriptRoot\..\..\build\dory\bin"
. "$PSScriptRoot\harness.ps1" -Tag 'dory'
foreach ($k in $Loops -split ',') { $null = Measure-Config 'dory' 'loops' @{ Loops = [int]$k; Ctx = $Ctx } @(0, 1) }
Say 'dory speed done'

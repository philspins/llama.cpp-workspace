# Speed of Nemotron Cascade 3 at 128K, with the same texts and rounds as the other models. Finished rows are skipped on a rerun.
param([string]$UBatches = '512,2048', [int]$Ctx = 131072)
. "$PSScriptRoot\harness.ps1" -Tag 'cascade3'
foreach ($u in $UBatches -split ',') { $null = Measure-Config 'cascade3' 'ubatch' @{ Model = 'cascade3'; Ctx = $Ctx; UBatch = [int]$u } @(0, 1) }
Say 'cascade3 speed done'

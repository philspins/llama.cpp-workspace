# Stage 1: does each candidate load and work, how fast is it without drafting, how much VRAM does it take at 128K?
. "$PSScriptRoot\harness.ps1" -Tag 'stage1'
$rs = @()
$ink = [ordered]@{
    'ortho-rco' = @{ ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf'); CpuMoeLayers = 4 }
    'ortho-ap'  = @{ ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf'); CpuMoeLayers = 2 }
    'old'       = @{ ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf'); CpuMoeLayers = 0 }
}
foreach ($k in $ink.Keys) { foreach ($c in 32768, 131072) { $rs += Measure-Config 'inkling' "quick-$k" (With $ink[$k] @{ Ctx = $c; Spec = 'none'; UBatch = 256 }) @(0, 1) } }
foreach ($c in 32768, 131072) { $rs += Measure-Config 'defiant' 'quick' @{ Ctx = $c; Spec = 'none'; UBatch = 512 } @(0, 1) }
$rs += Measure-Config 'defiant' 'quick-orig' @{ Ctx = 131072; Spec = 'none'; UBatch = 512; ModelPath = (Get-ModelPath 'Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K.gguf') } @(0, 1)
Say 'stage 1 done'

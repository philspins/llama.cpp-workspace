<#
.SYNOPSIS
  Download GGUF models for a 12 GB NVIDIA GPU into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.

.PARAMETER Only
  One or more model tags: moe, small, dense, or all. Default: moe.

.EXAMPLE
  .\nvidia\download-models.ps1                 # moe (26.2 GiB, two split files)
  .\nvidia\download-models.ps1 -Only small
  .\nvidia\download-models.ps1 -Only moe,small
#>
param([ValidateSet('all', 'moe', 'small', 'dense')][string[]]$Only = @('moe'))

. "$PSScriptRoot\common.ps1"

# Files are paths inside the Hugging Face repo; each is saved to $ModelsDir under its file name.
# Split GGUFs (-0000N-of-0000M) must all be in the same folder; llama.cpp loads the rest
# automatically when given the -00001- file.
$models = @(
    # Main model: Qwen4-35B-A3B-Unbound (MoE, ~3B active per token), RCO-IQ3_S, 26.2 GiB in two parts.
    # Bigger than 12 GB VRAM, but only ~3B weights are used per token, so keeping some expert layers
    # in system RAM (--n-cpu-moe) is still fast. Run it with .\nvidia\launch-qwen.ps1.
    @{ Tag = 'moe'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @(
        'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf',
        'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf') },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Fits fully in VRAM with lots of room for context.
    @{ Tag = 'small'; Repo = 'unsloth/Qwen3.5-2B-GGUF'; Files = @('Qwen3.5-2B-Q4_0.gguf') },
    # Dense Qwen3.8-27B IQ4_XS (13.4 GiB) from the Intel setup. It does NOT fit in 12 GB: some layers
    # run on the CPU and every token must pass through them, so expect it to be much slower than 'moe'.
    @{ Tag = 'dense'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @('Qwen3.8-27B-UD-IQ4_XS.gguf') }
)

New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

foreach ($m in $models) {
    if ($Only -notcontains 'all' -and $Only -notcontains $m.Tag) { continue }
    foreach ($file in $m.Files) {
        $dest = Join-Path $ModelsDir (Split-Path $file -Leaf)
        $url  = "https://huggingface.co/$($m.Repo)/resolve/main/$($file)?download=true"
        Write-Host "Downloading [$($m.Tag)] $($m.Repo)/$file -> $dest"
        Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-C', '-', '-o', $dest, $url)
    }
}
Get-ChildItem $ModelsDir -Filter *.gguf | Format-Table Name, @{n = 'GiB'; e = { [math]::Round($_.Length / 1GB, 2) } }

<#
.SYNOPSIS
  Download the GGUF models used by this workspace into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.

.PARAMETER Only
  One or more model tags: big, small, uncensored, or all. Default: big and small.

.EXAMPLE
  .\intel\download-models.ps1                     # big + small
  .\intel\download-models.ps1 -Only small
  .\intel\download-models.ps1 -Only uncensored    # 26.2 GiB, two split files
  .\intel\download-models.ps1 -Only all
#>
param([ValidateSet('all', 'big', 'small', 'uncensored')][string[]]$Only = @('big', 'small'))

. "$PSScriptRoot\common.ps1"

# Files are paths inside the Hugging Face repo; each is saved to $ModelsDir under its file name.
# Split GGUFs (-0000N-of-0000M) must all be downloaded into the same folder; llama.cpp loads the
# rest automatically when given the -00001- file.
$models = @(
    # Main model: Qwen3.8-27B, unsloth dynamic IQ4_XS quant (13.4 GiB) - fits the Arc 140T's ~16 GB.
    @{ Tag = 'big';   Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @('Qwen3.8-27B-UD-IQ4_XS.gguf') },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Q4_0 is the NPU's primary supported format.
    @{ Tag = 'small'; Repo = 'unsloth/Qwen3.5-2B-GGUF';  Files = @('Qwen3.5-2B-Q4_0.gguf') },
    # Uncensored: Qwen4-35B-A3B-Unbound (MoE, 256 experts, ~3B active; arch qwen4exp), RCO-IQ3_S quant,
    # 26.2 GiB in two parts (15.47 + 10.73 GiB). Too big for the iGPU's ~16 GB, so it needs experts
    # kept in system RAM (e.g. --n-cpu-moe) and most of the 32 GB of RAM.
    @{ Tag = 'uncensored'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @(
        'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf',
        'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf') }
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

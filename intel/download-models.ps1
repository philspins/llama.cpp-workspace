<#
.SYNOPSIS
  Download the GGUF models used by this workspace into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.

.EXAMPLE
  .\intel\download-models.ps1            # both models
  .\intel\download-models.ps1 -Only small
#>
param([ValidateSet('all', 'big', 'small')][string]$Only = 'all')

. "$PSScriptRoot\common.ps1"

$models = @(
    # Main model: Qwen3.8-27B, unsloth dynamic IQ4_XS quant (13.4 GiB) - fits the Arc 140T's ~16 GB.
    @{ Tag = 'big';   Repo = 'unsloth/Qwen3.8-27B-GGUF'; File = 'Qwen3.8-27B-UD-IQ4_XS.gguf' },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Q4_0 is the NPU's primary supported format.
    @{ Tag = 'small'; Repo = 'unsloth/Qwen3.5-2B-GGUF';  File = 'Qwen3.5-2B-Q4_0.gguf' }
)

New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

foreach ($m in $models) {
    if ($Only -ne 'all' -and $Only -ne $m.Tag) { continue }
    $dest = Join-Path $ModelsDir $m.File
    $url  = "https://huggingface.co/$($m.Repo)/resolve/main/$($m.File)?download=true"
    Write-Host "Downloading $($m.Repo)/$($m.File) -> $dest"
    Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-C', '-', '-o', $dest, $url)
}
Get-ChildItem $ModelsDir -Filter *.gguf | Format-Table Name, @{n = 'GiB'; e = { [math]::Round($_.Length / 1GB, 2) } }

<#
.SYNOPSIS
  Download GGUF models for a 12 GB NVIDIA GPU into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.

.PARAMETER Only
  One or more model tags: moe, engram-q8, mmproj-q8, mmproj-bf16, small, dense, or all. Default: moe.

.EXAMPLE
  .\nvidia\download-models.ps1                 # moe (26.2 GiB, two split files)
  .\nvidia\download-models.ps1 -Only small
  .\nvidia\download-models.ps1 -Only moe,small
  .\nvidia\download-models.ps1 -Only engram-q8      # 20.3 GiB Q8_0 embedding table for 'moe'
  .\nvidia\download-models.ps1 -Only mmproj-q8      # 586 MiB vision projector for 'moe' (image input)
#>
param([ValidateSet('all', 'moe', 'engram-q8', 'mmproj-q8', 'mmproj-bf16', 'small', 'dense')][string[]]$Only = @('moe'))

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
    # Optional higher-precision engram (per-layer embedding) table for 'moe': Q8_0 instead of the IQ4_NL
    # one in part 2 (20.3 GiB). It stays on CPU and is read from disk on demand, so it costs disk space,
    # not VRAM. Use with: .\nvidia\launch-qwen.ps1 -Engram q8   (needs part 1 of 'moe'; part 2 can stay)
    @{ Tag = 'engram-q8'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @(
        'engram/Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file') },
    # Vision projectors (mmproj) for 'moe': needed for image input. Use with: .\nvidia\launch-qwen.ps1 -Vision q8
    @{ Tag = 'mmproj-q8'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @('mmproj-Q8_0.gguf') },
    @{ Tag = 'mmproj-bf16'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @('mmproj-BF16.gguf') },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Fits fully in VRAM with lots of room for context.
    @{ Tag = 'small'; Repo = 'unsloth/Qwen3.5-2B-GGUF'; Files = @('Qwen3.5-2B-Q4_0.gguf') },
    # Dense Qwen3.8-27B IQ4_XS (13.4 GiB) from the Intel setup. It does NOT fit in 12 GB: some layers
    # run on the CPU and every token must pass through them, so expect it to be much slower than 'moe'.
    @{ Tag = 'dense'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @('Qwen3.8-27B-UD-IQ4_XS.gguf') }
)

# SHA-256 published on Hugging Face, checked after download where known.
$sha256 = @{
    'Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file' = '5264f7d48ed90012e76c38346b24baa1d7e104bec5ddf56f1f343c1d1b93b17c'
    'mmproj-Q8_0.gguf' = 'e06be4b4d600cbb7a5f6cea9aabe17727d7db755ec6e7dc7c19dd4c25028acd6'
    'mmproj-BF16.gguf' = '0b6ddbf8bf4aa1ed9534457cd2cb694b16bea0914410e41c454dc6938018237e'
}

New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

foreach ($m in $models) {
    if ($Only -notcontains 'all' -and $Only -notcontains $m.Tag) { continue }
    foreach ($file in $m.Files) {
        $dest = Join-Path $ModelsDir (Split-Path $file -Leaf)
        $url  = "https://huggingface.co/$($m.Repo)/resolve/main/$($file)?download=true"
        Write-Host "Downloading [$($m.Tag)] $($m.Repo)/$file -> $dest"
        Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-C', '-', '-o', $dest, $url)
        $want = $sha256[(Split-Path $file -Leaf)]
        if ($want) {
            Write-Host "Checking SHA-256 of $dest"
            $got = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($got -ne $want) { throw "SHA-256 mismatch for $dest (got $got, expected $want). Delete it and re-run." }
        }
    }
}
Get-ChildItem $ModelsDir -Filter *.gguf* | Format-Table Name, @{n = 'GiB'; e = { [math]::Round($_.Length / 1GB, 2) } }

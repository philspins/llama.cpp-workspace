<#
.SYNOPSIS
  Download GGUF models for a 12 GB NVIDIA GPU into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.

.PARAMETER Only
  One or more model tags: moe, engram-q8, mmproj-q8, mmproj-bf16, small, dense, flint, flint-q3,
  flint-lora, flint-draft, loyal, or all. Default: moe.

.EXAMPLE
  .\nvidia\download-models.ps1                 # moe (26.2 GiB, two split files)
  .\nvidia\download-models.ps1 -Only small
  .\nvidia\download-models.ps1 -Only moe,small
  .\nvidia\download-models.ps1 -Only engram-q8      # 20.3 GiB Q8_0 embedding table for 'moe'
  .\nvidia\download-models.ps1 -Only mmproj-q8      # 586 MiB vision projector for 'moe' (image input)
  .\nvidia\download-models.ps1 -Only flint,flint-lora,flint-draft,loyal   # what launch-flint.ps1 and launch-loyal.ps1 use
#>
param([ValidateSet('all', 'moe', 'engram-q8', 'mmproj-q8', 'mmproj-bf16', 'small', 'dense', 'flint', 'flint-q3', 'flint-lora', 'flint-draft', 'loyal')][string[]]$Only = @('moe'))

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
    @{ Tag = 'dense'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @('Qwen3.8-27B-UD-IQ4_XS.gguf') },
    # Flint v1.1 (coding MoE, 39.8B, ~2.5B active), Unsloth UD-Q4_K_XL (23.4 GiB): experts Q4_K/Q5_K,
    # everything else Q8_0. Run it with .\nvidia\launch-flint.ps1. flint-q3 is the smaller UD-Q3_K_XL (17.3 GiB).
    @{ Tag = 'flint'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @('flint-v1.1-UD-Q4_K_XL.gguf') },
    @{ Tag = 'flint-q3'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @('flint-v1.1-UD-Q3_K_XL.gguf') },
    # AtomicChat's refusal-removal adapter for Flint v1.1 (120 MiB), applied at load by launch-flint.ps1.
    @{ Tag = 'flint-lora'; Repo = 'AtomicChat/Flint-v1.1-Uncensored-GGUF'; Files = @('Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf') },
    # DFlash2 draft model for Flint (413 MiB), for launch-flint.ps1 -Spec dflash2.
    @{ Tag = 'flint-draft'; Repo = 'incoai/Flint-DFlash2-GGUF'; Files = @('Flint-DFlash2-Q8_0.gguf') },
    # Loyal 6GB: ternary Qwen3.8-27B (5.7 GiB), fits in VRAM. Needs the patched build: .\nvidia\build-loyal.ps1
    @{ Tag = 'loyal'; Repo = 'LoyalAI/loyal-6gb'; Files = @('loyal-6gb.gguf') }
)

# SHA-256 published on Hugging Face, checked after download where known.
$sha256 = @{
    'Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file' = '5264f7d48ed90012e76c38346b24baa1d7e104bec5ddf56f1f343c1d1b93b17c'
    'mmproj-Q8_0.gguf' = 'e06be4b4d600cbb7a5f6cea9aabe17727d7db755ec6e7dc7c19dd4c25028acd6'
    'mmproj-BF16.gguf' = '0b6ddbf8bf4aa1ed9534457cd2cb694b16bea0914410e41c454dc6938018237e'
    'flint-v1.1-UD-Q4_K_XL.gguf' = '22053cd4ac82aeb5b2cef4254e0d729635e0e9741796633788fbb9a06e577d59'
    'flint-v1.1-UD-Q3_K_XL.gguf' = '33a03fc567d6eacfa94445c7f2b6cdd6f08c982e5a653b494b9f72b0647381a3'
    # The adapter revision that kingjones777 measured (no loops on 30 ordinary prompts).
    'Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf' = '1558d7308ea2b8f39cedc90406bac84dc236c0d868155c90f2c3eb98218eeb0a'
    'Flint-DFlash2-Q8_0.gguf' = 'b44f532a185ad2cef67742b4f844a179c75e3e973b4cfd8025fdcb796d17259a'
    'loyal-6gb.gguf' = 'fd6c4ab8bad7bd626b70c14fe139818b2501c54ced96130672afc01aed8ec079'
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

# Model catalogue shared by download-models.ps1 and watch-download.ps1.
# Each file: Path inside the Hugging Face repo (saved to $ModelsDir under its leaf name),
# Size in bytes (for progress), Sha256 when the publisher lists one ('' = not checked).
# Split GGUFs (-0000N-of-0000M) must all be downloaded into the same folder; llama.cpp loads the
# rest automatically when given the -00001- file.
$Models = @(
    # Main model: Qwen3.8-27B, unsloth dynamic IQ4_XS quant (13.4 GiB) - fits the Arc 140T's ~16 GB.
    @{ Tag = 'big'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @(
        @{ Path = 'Qwen3.8-27B-UD-IQ4_XS.gguf'; Size = 14352911264; Sha256 = '' }) },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Q4_0 is the NPU's primary supported format.
    @{ Tag = 'small'; Repo = 'unsloth/Qwen3.5-2B-GGUF'; Files = @(
        @{ Path = 'Qwen3.5-2B-Q4_0.gguf'; Size = 1214873856; Sha256 = '' }) },
    # Uncensored: Qwen4-35B-A3B-Unbound (MoE, 256 experts, ~3B active; arch qwen4exp), RCO-IQ3_S quant,
    # 26.2 GiB in two parts. Part 2 is only the per-layer embedding (PLE / "engram") table at IQ4_NL.
    # See launch-qwen.ps1 for how it is split between GPU, RAM and disk.
    @{ Tag = 'uncensored'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @(
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'; Size = 16613949568
           Sha256 = 'ad14c149e5b7cb152647b295b260fd2a79364c6868e803cb760ab759bafade58' },
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'; Size = 11520258240
           Sha256 = '419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4' }) },
    # Optional higher-precision engram table for the model above: Q8_0 instead of IQ4_NL (20.3 GiB).
    # It stays on CPU and is read from disk on demand, so it costs disk space, not GPU memory.
    # Use with: .\intel\launch-qwen.ps1 -Engram q8   (needs part 1 above; part 2 can stay in place)
    @{ Tag = 'engram-q8'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Files = @(
        @{ Path = 'engram/Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'; Size = 21760487616
           Sha256 = '5264f7d48ed90012e76c38346b24baa1d7e104bec5ddf56f1f343c1d1b93b17c' }) }
)

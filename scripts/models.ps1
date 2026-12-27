# Model catalogue shared by download-models.ps1 and watch-downloads.ps1. Dot-source it.
# Each entry: Tags (the first is the main name, the rest are older names that still work), the
# Hugging Face Repo and Rev (branch, tag or commit; 'main' if not given), and its Files: Path inside
# the repo (saved to $ModelsDir under its leaf name), Size in bytes, Sha256 when the publisher lists
# one ('' = not checked). Split GGUFs (-0000N-of-0000M) must be in the same folder; llama.cpp loads
# the rest when given the -00001- file.

$ModelsDir = if ($env:LLAMA_MODELS_DIR) { $env:LLAMA_MODELS_DIR } else { 'C:\models' }

$Models = @(
    # Qwen4-35B-A3B-Unbound (MoE, ~3B active per token), RCO-IQ3_S, 26.2 GiB in two parts. Part 2 is
    # only the per-layer embedding ("engram") table at IQ4_NL. Pinned to v1.4: v2.0 replaced part 1
    # and the vision projectors, and the launchers check the v1.4 sizes.
    # Run with nvidia\launch-qwen.ps1 or intel\launch-qwen.ps1.
    @{ Tags = @('moe', 'uncensored'); Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'; Size = 16613949568
           Sha256 = 'ad14c149e5b7cb152647b295b260fd2a79364c6868e803cb760ab759bafade58' },
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'; Size = 11520258240
           Sha256 = '419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4' }) },
    # Higher-precision engram table for 'moe': Q8_0 instead of IQ4_NL (20.3 GiB). It stays on the CPU
    # and is read from disk on demand, so it costs disk space, not VRAM. Launchers: -Engram q8.
    @{ Tags = @('engram-q8'); Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'engram/Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'; Size = 21760487616
           Sha256 = '5264f7d48ed90012e76c38346b24baa1d7e104bec5ddf56f1f343c1d1b93b17c' }) },
    # Vision projectors for 'moe' (image input). nvidia\launch-qwen.ps1 -Vision q8 | bf16.
    @{ Tags = @('mmproj-q8'); Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'mmproj-Q8_0.gguf'; Size = 614194752; Sha256 = 'e06be4b4d600cbb7a5f6cea9aabe17727d7db755ec6e7dc7c19dd4c25028acd6' }) },
    @{ Tags = @('mmproj-bf16'); Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'mmproj-BF16.gguf'; Size = 902822592; Sha256 = '0b6ddbf8bf4aa1ed9534457cd2cb694b16bea0914410e41c454dc6938018237e' }) },
    # Dense Qwen3.8-27B, Unsloth dynamic IQ4_XS (13.4 GiB). Fits the Arc 140T's ~16 GB; on a 12 GB
    # NVIDIA GPU some layers run on the CPU, so it is much slower there than 'moe'.
    @{ Tags = @('dense', 'big'); Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @(
        @{ Path = 'Qwen3.8-27B-UD-IQ4_XS.gguf'; Size = 14352911264; Sha256 = '4b194b34ecec99fdfb74caef84445ccd01c987de87d96ae8ca50dc434b4b0a38' }) },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Q4_0 is the Intel NPU's primary supported format.
    @{ Tags = @('small'); Repo = 'unsloth/Qwen3.5-2B-GGUF'; Files = @(
        @{ Path = 'Qwen3.5-2B-Q4_0.gguf'; Size = 1214873856; Sha256 = 'cd70221bebaee0503e0f6717e174250cd7825aa88438b3aabec9ad55731d9bb1' }) },
    # Flint v1.1 (coding MoE, 39.8B, ~2.5B active), Unsloth UD-Q4_K_XL (23.4 GiB): experts Q4_K/Q5_K,
    # everything else Q8_0. Run with nvidia\launch-flint.ps1. flint-q3 is UD-Q3_K_XL (17.3 GiB).
    @{ Tags = @('flint'); Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q4_K_XL.gguf'; Size = 25105479424; Sha256 = '22053cd4ac82aeb5b2cef4254e0d729635e0e9741796633788fbb9a06e577d59' }) },
    @{ Tags = @('flint-q3'); Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q3_K_XL.gguf'; Size = 18544260864; Sha256 = '33a03fc567d6eacfa94445c7f2b6cdd6f08c982e5a653b494b9f72b0647381a3' }) },
    # Smaller Flint quants that fit the Arc 140T's ~16 GB whole: UD-IQ3_XXS (13.6 GiB) and UD-Q2_K_XL
    # (12.7 GiB). Both lose clearly more quality than 'flint'. Run with intel\run.ps1 -Model <file>.
    @{ Tags = @('flint-iq3'); Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-IQ3_XXS.gguf'; Size = 14584710912; Sha256 = 'ed3bd0d02b69dcb4a9bef0b5dc523ce29287c3ecf3797b2186761e576c34915d' }) },
    @{ Tags = @('flint-q2'); Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q2_K_XL.gguf'; Size = 13611491072; Sha256 = 'fc6c6d8f852b73fd56d5c602e1928ac943cb9862d4ca9466489fdbfe367f6f33' }) },
    # AtomicChat's refusal-removal adapter for Flint v1.1 (120 MiB), the revision kingjones777
    # measured (no loops on 30 ordinary prompts). Applied at load by launch-flint.ps1.
    @{ Tags = @('flint-lora'); Repo = 'AtomicChat/Flint-v1.1-Uncensored-GGUF'; Files = @(
        @{ Path = 'Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf'; Size = 125686880
           Sha256 = '1558d7308ea2b8f39cedc90406bac84dc236c0d868155c90f2c3eb98218eeb0a' }) },
    # DFlash2 draft model for Flint (413 MiB), for launch-flint.ps1 -Spec dflash2.
    @{ Tags = @('flint-draft'); Repo = 'incoai/Flint-DFlash2-GGUF'; Files = @(
        @{ Path = 'Flint-DFlash2-Q8_0.gguf'; Size = 433467072; Sha256 = 'b44f532a185ad2cef67742b4f844a179c75e3e973b4cfd8025fdcb796d17259a' }) },
    # Muse Glimmer 1.5 30B Uncensored (dense, AtomicChat's refusal edit baked in at 1.1). 'muse' is
    # RCO IQ2_XXS_RL (9.1 GiB, 88.5% next-token agreement with BF16): it fits a 12 GB GPU with some
    # context. 'muse-q4' is Q4_K_M (15.8 GiB), the card's default, too big for 12 GB of VRAM.
    # The Muse entries are pinned to the repo commit of 2026-12-22.
    @{ Tags = @('muse'); Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'Muse-Glimmer-1.5-30B-Uncensored-RCO-9800M-IQ2_XXS_RL.gguf'; Size = 9799984576
           Sha256 = '3a54d089720938448777a44ae8a9dd546b64bc7d2b90558e26facf34ca613b86' }) },
    @{ Tags = @('muse-q4'); Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'Muse-Glimmer-1.5-30B-Uncensored-Q4_K_M.gguf'; Size = 16935316192
           Sha256 = '8550cacbb313e343263de526873a3b2300da712b92e7600be4e3b1301c7381a3' }) },
    # Vision projector for Muse (3.6 GiB, unchanged by the edit). F16 is the card's choice for the CPU,
    # where launch-muse.ps1 keeps it: the weights leave no VRAM for it.
    @{ Tags = @('muse-mmproj'); Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'mmproj-Muse-Glimmer-1.5-30B-Uncensored-F16.gguf'; Size = 3849174048
           Sha256 = 'c59b3318db3e93dda9c60a651b4fcbff81451540946b5ee46ea1dfe1a8d146c7' }) },
    # DFlash2 draft model for Muse (1.5 GiB, original weights), for launch-muse.ps1 -Spec dflash2.
    # The Q8_0 drafter (2.8 GiB) does not fit next to 'muse' on 12 GB.
    @{ Tags = @('muse-draft'); Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'dflash-Muse-Glimmer-1.5-30B-Q4_0.gguf'; Size = 1573620736
           Sha256 = 'ade49be1cfe1eb9c697431ebd0c86533529207ce19bebc8b98d1ecabe755611a' }) },
    # Loyal 6GB: ternary Qwen3.8-27B (5.7 GiB). Needs the patched build: nvidia\build-loyal.ps1
    @{ Tags = @('loyal'); Repo = 'LoyalAI/loyal-6gb'; Files = @(
        @{ Path = 'loyal-6gb.gguf'; Size = 6163839520; Sha256 = 'fd6c4ab8bad7bd626b70c14fe139818b2501c54ced96130672afc01aed8ec079' }) },
    # Vision projector for Loyal: the stock Qwen3.8-27B one (Unsloth F16, 885 MiB). Loyal ships none.
    # Its runtime rotation acts inside the matmuls, so the hidden state keeps the Qwen3.8 layout the
    # projector writes into, but the ternary training may have changed how well images work.
    # Not tested. Saved as mmproj-F16.gguf. launch-loyal.ps1 -Vision f16.
    @{ Tags = @('loyal-mmproj'); Repo = 'unsloth/Qwen3.8-27B-GGUF'; Rev = '4af51b3542f775b0a8e4b310bfb3f17e01c306c9'; Files = @(
        @{ Path = 'mmproj-F16.gguf'; Size = 927607488; Sha256 = 'cbb841a9ee0636b2ec172f5bb8df2ea8dfeb01e90fe7c6126581d662a0b4e43e' }) }
)

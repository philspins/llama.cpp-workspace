# Model catalogue shared by download-models.ps1 and watch-downloads.ps1. Dot-source it.
# Each entry: Tags (the first is the main name, the rest are older names that still work), the
# Folder in $ModelsDir (one per main model, with everything it needs), the Hugging Face Repo and Rev
# (branch, tag or commit; 'main' if not given), and its Files: Path inside the repo (saved under its
# leaf name, or As), Size in bytes, Sha256 when the publisher lists one ('' = not checked). Split GGUFs (-0000N-of-0000M) must be in the same folder; llama.cpp loads
# the rest when given the -00001- file.

. "$PSScriptRoot\model-path.ps1"   # $ModelsDir, Get-ModelPath

$Models = @(
    # Qwen4-35B-A3B-Unbound (MoE, ~3B active per token), RCO-IQ3_S, 26.2 GiB in two parts. Part 2 is
    # only the per-layer embedding ("engram") table at IQ4_NL. Pinned to v1.4: v2.0 replaced part 1
    # and the vision projectors, and the launchers check the v1.4 sizes.
    # Run with nvidia\launch-qwen.ps1 or intel\launch-qwen.ps1.
    @{ Tags = @('moe', 'uncensored'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'; Size = 16613949568
           Sha256 = 'ad14c149e5b7cb152647b295b260fd2a79364c6868e803cb760ab759bafade58' },
        @{ Path = 'RCO-IQ3_S/Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'; Size = 11520258240
           Sha256 = '419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4' }) },
    # Higher-precision engram table for 'moe': Q8_0 instead of IQ4_NL (20.3 GiB). It stays on the CPU
    # and is read from disk on demand, so it costs disk space, not VRAM. Launchers: -Engram q8.
    @{ Tags = @('engram-q8'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'engram/Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file'; Size = 21760487616
           Sha256 = '5264f7d48ed90012e76c38346b24baa1d7e104bec5ddf56f1f343c1d1b93b17c' }) },
    # Vision projectors for 'moe' (image input). nvidia\launch-qwen.ps1 -Vision q8 | bf16.
    @{ Tags = @('mmproj-q8'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'mmproj-Q8_0.gguf'; Size = 614194752; Sha256 = 'e06be4b4d600cbb7a5f6cea9aabe17727d7db755ec6e7dc7c19dd4c25028acd6' }) },
    @{ Tags = @('mmproj-bf16'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = 'v1.4'; Files = @(
        @{ Path = 'mmproj-BF16.gguf'; Size = 902822592; Sha256 = '0b6ddbf8bf4aa1ed9534457cd2cb694b16bea0914410e41c454dc6938018237e' }) },
    # Dense Qwen3.8-27B, Unsloth dynamic IQ4_XS (13.4 GiB). Fits the Arc 140T's ~16 GB; on a 12 GB
    # NVIDIA GPU some layers run on the CPU, so it is much slower there than 'moe'.
    @{ Tags = @('dense', 'big'); Folder = 'Qwen3.8-27B'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Files = @(
        @{ Path = 'Qwen3.8-27B-UD-IQ4_XS.gguf'; Size = 14352911264; Sha256 = '4b194b34ecec99fdfb74caef84445ccd01c987de87d96ae8ca50dc434b4b0a38' }) },
    # Small/fast model: Qwen3.5-2B Q4_0 (1.1 GiB). Q4_0 is the Intel NPU's primary supported format.
    @{ Tags = @('small'); Folder = 'Qwen3.5-2B'; Repo = 'unsloth/Qwen3.5-2B-GGUF'; Files = @(
        @{ Path = 'Qwen3.5-2B-Q4_0.gguf'; Size = 1214873856; Sha256 = 'cd70221bebaee0503e0f6717e174250cd7825aa88438b3aabec9ad55731d9bb1' }) },
    # Flint v1.1 (coding MoE, 39.8B, ~2.5B active), Unsloth UD-Q4_K_XL (23.4 GiB): experts Q4_K/Q5_K,
    # everything else Q8_0. Run with nvidia\launch-flint.ps1. flint-q3 is UD-Q3_K_XL (17.3 GiB).
    @{ Tags = @('flint'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q4_K_XL.gguf'; Size = 25105479424; Sha256 = '22053cd4ac82aeb5b2cef4254e0d729635e0e9741796633788fbb9a06e577d59' }) },
    @{ Tags = @('flint-q3'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q3_K_XL.gguf'; Size = 18544260864; Sha256 = '33a03fc567d6eacfa94445c7f2b6cdd6f08c982e5a653b494b9f72b0647381a3' }) },
    # Smaller Flint quants that fit the Arc 140T's ~16 GB whole: UD-IQ3_XXS (13.6 GiB) and UD-Q2_K_XL
    # (12.7 GiB). Both lose clearly more quality than 'flint'. Run with intel\run.ps1 -Model <file>.
    @{ Tags = @('flint-iq3'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-IQ3_XXS.gguf'; Size = 14584710912; Sha256 = 'ed3bd0d02b69dcb4a9bef0b5dc523ce29287c3ecf3797b2186761e576c34915d' }) },
    @{ Tags = @('flint-q2'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'unsloth/flint-v1.1-GGUF'; Files = @(
        @{ Path = 'flint-v1.1-UD-Q2_K_XL.gguf'; Size = 13611491072; Sha256 = 'fc6c6d8f852b73fd56d5c602e1928ac943cb9862d4ca9466489fdbfe367f6f33' }) },
    # AtomicChat's refusal-removal adapter for Flint v1.1 (120 MiB), the revision kingjones777
    # measured (no loops on 30 ordinary prompts). Applied at load by launch-flint.ps1.
    @{ Tags = @('flint-lora'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'AtomicChat/Flint-v1.1-Uncensored-GGUF'; Files = @(
        @{ Path = 'Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf'; Size = 125686880
           Sha256 = '1558d7308ea2b8f39cedc90406bac84dc236c0d868155c90f2c3eb98218eeb0a' }) },
    # DFlash2 draft model for Flint (413 MiB), for launch-flint.ps1 -Spec dflash2.
    @{ Tags = @('flint-draft'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'incoai/Flint-DFlash2-GGUF'; Files = @(
        @{ Path = 'Flint-DFlash2-Q8_0.gguf'; Size = 433467072; Sha256 = 'b44f532a185ad2cef67742b4f844a179c75e3e973b4cfd8025fdcb796d17259a' }) },
    # Muse Glimmer 1.5 30B Uncensored (dense, AtomicChat's refusal edit baked in at 1.1). 'muse' is
    # RCO IQ2_XXS_RL (9.1 GiB, 88.5% next-token agreement with BF16): it fits a 12 GB GPU with some
    # context. 'muse-q4' is Q4_K_M (15.8 GiB), the card's default, too big for 12 GB of VRAM.
    # The Muse entries are pinned to the repo commit of 2026-12-22.
    @{ Tags = @('muse'); Folder = 'Muse-Glimmer-1.5-30B-Uncensored'; Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'Muse-Glimmer-1.5-30B-Uncensored-RCO-9800M-IQ2_XXS_RL.gguf'; Size = 9799984576
           Sha256 = '3a54d089720938448777a44ae8a9dd546b64bc7d2b90558e26facf34ca613b86' }) },
    @{ Tags = @('muse-q4'); Folder = 'Muse-Glimmer-1.5-30B-Uncensored'; Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'Muse-Glimmer-1.5-30B-Uncensored-Q4_K_M.gguf'; Size = 16935316192
           Sha256 = '8550cacbb313e343263de526873a3b2300da712b92e7600be4e3b1301c7381a3' }) },
    # Vision projector for Muse (3.6 GiB, unchanged by the edit). F16 is the card's choice for the CPU,
    # where launch-muse.ps1 keeps it: the weights leave no VRAM for it.
    @{ Tags = @('muse-mmproj'); Folder = 'Muse-Glimmer-1.5-30B-Uncensored'; Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'mmproj-Muse-Glimmer-1.5-30B-Uncensored-F16.gguf'; Size = 3849174048
           Sha256 = 'c59b3318db3e93dda9c60a651b4fcbff81451540946b5ee46ea1dfe1a8d146c7' }) },
    # DFlash2 draft model for Muse (1.5 GiB, original weights), for launch-muse.ps1 -Spec dflash2.
    # The Q8_0 drafter (2.8 GiB) does not fit next to 'muse' on 12 GB.
    @{ Tags = @('muse-draft'); Folder = 'Muse-Glimmer-1.5-30B-Uncensored'; Repo = 'AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF'; Rev = 'e7a89419e5ef0e888720dd2eca9c7e76fdbfb9a2'; Files = @(
        @{ Path = 'dflash-Muse-Glimmer-1.5-30B-Q4_0.gguf'; Size = 1573620736
           Sha256 = 'ade49be1cfe1eb9c697431ebd0c86533529207ce19bebc8b98d1ecabe755611a' }) },
    # Loyal 6GB: ternary Qwen3.8-27B (5.7 GiB). Needs the patched build: nvidia\build-loyal.ps1
    @{ Tags = @('loyal'); Folder = 'Loyal-6GB'; Repo = 'LoyalAI/loyal-6gb'; Files = @(
        @{ Path = 'loyal-6gb.gguf'; Size = 6163839520; Sha256 = 'fd6c4ab8bad7bd626b70c14fe139818b2501c54ced96130672afc01aed8ec079' }) },
    # Vision projector for Loyal: the stock Qwen3.8-27B one (Unsloth F16, 885 MiB). Loyal ships none.
    # Its runtime rotation acts inside the matmuls, so the hidden state keeps the Qwen3.8 layout the
    # projector writes into, but the ternary training may have changed how well images work.
    # Not tested. Saved as mmproj-F16.gguf. launch-loyal.ps1 -Vision f16.
    @{ Tags = @('loyal-mmproj'); Folder = 'Loyal-6GB'; Repo = 'unsloth/Qwen3.8-27B-GGUF'; Rev = '4af51b3542f775b0a8e4b310bfb3f17e01c306c9'; Files = @(
        @{ Path = 'mmproj-F16.gguf'; Size = 927607488; Sha256 = 'cbb841a9ee0636b2ec172f5bb8df2ea8dfeb01e90fe7c6126581d662a0b4e43e' }) },
    # Small DFlash2 drafter for Muse (322 MiB): the only one that fits next to it at 128K. Our tuned setup uses it.
    @{ Tags = @('muse-draft-small'); Folder = 'Muse-Glimmer-1.5-30B-Uncensored'; Repo = 'realmistaking/Muse-Glimmer-1.5-30B-DFlash2-CompactVRAM-309MiB-563MiB-GGUF'; Rev = 'aaef5f1dd18c71f35e3f353b34b5c2c0d7ae862a'; Files = @(
        @{ Path = 'Glimmer-1.5-30B-DFlash2-309MiB-stock-IQ2_XXS.gguf'; Size = 337532576
           Sha256 = '28eed3b3b9aa6634a762d316158870654ed02ee43c1dc1c956940e5ea8f56a53' }) },
    # Inkling 2 Mini, Ortho RCO Q2_K_XL (26B MoE, 3.4B active). Run with nvidia\launch-inkling.ps1, with inkling-mmproj.
    @{ Tags = @('inkling'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'Abiray/Inkling-2-Mini-Uncensored-Ortho-GGUF'; Rev = 'fdd604db139d6caa6f3e957667e4ded33f1b8fe5'; Files = @(
        @{ Path = 'Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf'; Size = 10074949792
           Sha256 = 'eb90ab32aadb7356f25e6c8b2be0c96806fdf441f2f1ae27fa0e3b9c2a987141' }) },
    # Vision projector for Inkling.
    @{ Tags = @('inkling-mmproj'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'AtomicChat/Inkling-2-Mini-Uncensored-GGUF'; Rev = '4b457daad93cca8209d082d2fd50b6e09849460a'; Files = @(
        @{ Path = 'mmproj-Inkling-2-Mini-Uncensored-F16.gguf'; Size = 639348448
           Sha256 = '5a72e0b6e2bef13c3f455f4edb85df0c752b92ff76ab46af879eae088163efe6' }) },
    # DSpark drafter for Inkling. Not in the tuned setup: it writes a little faster but takes VRAM from the experts.
    @{ Tags = @('inkling-draft'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'Abiray/Inkling-2-Mini-Uncensored-Ortho-GGUF'; Rev = 'fdd604db139d6caa6f3e957667e4ded33f1b8fe5'; Files = @(
        @{ Path = 'dspark-Inkling-2-Mini-Q8_0.gguf'; Size = 404128576
           Sha256 = '7cca0010feae71c25c8530b202e05fd9d1eae09f635ae4f5f31b9f20470e8c48' }) },
    # Tested on 2026-12-30 and not kept (nvidia\docs\model-evaluation-plan.md has the results): inkling-ap, inkling-ad,
    # inkling-dflash2, defiant, qwen38-2b and qwen38-2b-q8.
    @{ Tags = @('inkling-ap'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'Abiray/Inkling-2-Mini-Uncensored-Ortho-GGUF'; Rev = 'fdd604db139d6caa6f3e957667e4ded33f1b8fe5'; Files = @(
        @{ Path = 'Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf'; Size = 8610992384
           Sha256 = '2e8a7fb6222d361b703e8c44ace8805ad8f42ea0c1ceee8170c52dd4d2e55e07' }) },
    # Loops on coding tasks.
    @{ Tags = @('inkling-ad'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'AtomicChat/Inkling-2-Mini-Uncensored-GGUF'; Rev = '4b457daad93cca8209d082d2fd50b6e09849460a'; Files = @(
        @{ Path = 'experimental/2026-11-26/Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf'; Size = 7983844960
           Sha256 = '3602e1e4e5226f3c3ca2b5bcf708a6bb06a63721389029c3f902ddf1a42762a2' }) },
    # Made for Magnitude, not for llama.cpp.
    @{ Tags = @('inkling-dflash2'); Folder = 'Inkling-2-Mini-Uncensored-Ortho'; Repo = 'magnitudedev/Inkling-2-Mini-DFlash2-GGUF'; Rev = '4f46d7792b40671c19cb464f9f0aa34606371823'; Files = @(
        @{ Path = 'Inkling-2-Mini-DFlash2-BF16.gguf'; Size = 990076928
           Sha256 = '605d384c6c1f2ef1589d6a4f607df4a0a7d066767b4e6ee20f2a26b032d057a6' }) },
    # Defiant 9B and its vision projector. scripts\make-models.ps1 defiant-outq8 makes the file launch-defiant.ps1 uses.
    @{ Tags = @('defiant'); Folder = 'Qwen3.5-9B-Defiant-Fable-Uncensored'; Repo = 'DavidAU/Qwen3.5-9B-The-Defiant-Fable-Uncensored-Heretic-NEO-IMATRIX-MAX-MTP-GGUF'; Rev = '44338b9e1de418f4b7452a8289159d6ae48774cb'; Files = @(
        @{ Path = 'Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K.gguf'; Size = 8758814912
           Sha256 = '2e8be304734e365f6b77f95f255f7cbc3aa46dd112d4169f1ea5a42266e6ef76' },
        @{ Path = 'mmproj-F16.gguf'; As = 'mmproj-Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-F16.gguf'; Size = 918166080
           Sha256 = 'f70dc3509053962b0d0d3ee8a7eacebf5d60aa560cad78254ae8698516ae029f' }) },
    # Lost to 'small' on background requests (14 of 20 against 18).
    @{ Tags = @('qwen38-2b'); Folder = 'Qwen3.8-2B'; Repo = 'mradermacher/Qwen3.8-2B-Distill-heretic-i1-GGUF'; Rev = 'f8d92f8f8200ca3fe255efa7414fe53862dce6ee'; Files = @(
        @{ Path = 'Qwen3.8-2B-Distill-heretic.i1-Q4_0.gguf'; Size = 1204847584
           Sha256 = 'e347dcacbbbeab4cbc55cdc1b6297e1af78416d4411a2feba294475d189263aa' }) },
    # The same model at Q8_0, not censorship-edited.
    @{ Tags = @('qwen38-2b-q8'); Folder = 'Qwen3.8-2B'; Repo = 'empero-ai/Qwen3.8-2B-Distill-GGUF'; Rev = 'f4f73582d0b149595450c719b9a7521a03894f9c'; Files = @(
        @{ Path = 'Qwen3.8-2B-Q8_0.gguf'; Size = 2076674432
           Sha256 = '866773b0d68f09a1db9733555e92daff85b617f9a2e601773dff494c5ca2bbf2' }) },
    # Dory 2.0 4B (NVIDIA, looped hybrid, text only), refusals edited out. Needs nvidia\build-dory.ps1. Run with nvidia\launch-dory.ps1.
    @{ Tags = @('dory'); Folder = 'Dory2.0-4B-Abliterated'; Repo = 'Kujirachan/NVIDIA-Nemotron-Labs-Dory2.0-4B-CHiPS-Abliterated-GGUF'; Rev = '3bbd93108bd40bc25564eabb6a4d31744f62aeae'; Files = @(
        @{ Path = 'NVIDIA-Nemotron-Labs-Dory2.0-4B-CHiPS-Abliterated-Q8_0.gguf'; Size = 4386262048
           Sha256 = '9743b320cee5d576b8d672ee21b611e2a9271b2996a395a8dbfea0ef2a072358' }) },
    # Nemotron Cascade 3 30B-A3B (NVIDIA, agentic coding MoE, text only), refusals edited out. Tested 2027-01-01, not worth adding.
    @{ Tags = @('cascade3'); Folder = 'Nemotron-Cascade-3-30B-A3B-Abliterated'; Repo = 'BoldingBuilds/Nemotron-Labs-Cascade-3-30B-A3B-Abliterated-GGUF'; Rev = '51687bedba0fbf5cab15e182d48938f0f2c784a3'; Files = @(
        @{ Path = 'Cascade3-30B-A3B-Abliterated-Q4_K_M.gguf'; Size = 24515130624
           Sha256 = 'efe53276dc660c624eadbd13a22d15b8bf35f4ae2cbbe1007cc3e031ff811515' }) },
    # NemoChonk Nano 95B-A7B (Mistral 5 Nano preview), refusals edited out, GSQ-RCO IQ2_S. Runs out of memory with 32 GB of RAM.
    @{ Tags = @('nemochonk'); Folder = 'NemoChonk-Nano-95B-A7B-Uncensored'; Repo = 'Abiray/NemoChonk-Nano-95B-A7B-Preview-Uncensored-GSQ-RCO-GGUF'; Rev = 'f6c90266dd2b4d1124bef0f4a921accab38e2edb'; Files = @(
        @{ Path = 'NemoChonk-Nano-95B-A7B-Preview-Uncensored-GSQ-RCO-IQ2_S.gguf'; Size = 34279095904
           Sha256 = '531d9f748beecf98b5229b24d6137839013acef7d294c3d928ad03f808be0e07' }) },
    # AtomicChat's Q2 of Flint with the adapter merged: 87-92 t/s on 12 GB, but less exact than Q4.
    @{ Tags = @('flint-q2-uncensored'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'AtomicChat/Flint-v1.1-Uncensored-GGUF'; Rev = 'bc1afa997437bcefb243400cb393dd79870784bb'; Files = @(
        @{ Path = 'Flint-v1.1-Uncensored-experimental-Q2_K_XL.gguf'; Size = 13611490560
           Sha256 = '328896041e3971ecca403eeedf2570feead297bdeaa89ff39fb05aa16526fbd8' }) },
    # Importance matrix, for scripts\make-models.ps1 flint-merged.
    @{ Tags = @('flint-imatrix'); Folder = 'Flint-v1.1-Uncensored'; Repo = 'unsloth/flint-v1.1-GGUF'; Rev = '3a53d35c54c9cc25c24d535df4d262e10ab04b33'; Files = @(
        @{ Path = 'imatrix_unsloth.gguf_file'; Size = 225437664
           Sha256 = '1f1f03a7dc24a3f9d0521d6124e30b03081ab2fd30b4c158bc4e5ad7ddbf5074' }) },
    # For scripts\make-models.ps1 qwen4-mtpv6, which makes the Qwen4 file our tuned setup uses.
    @{ Tags = @('qwen4-mtp'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound-GGUF'; Rev = '3da7f9fd95397400b7971529408fd4bfa794a2a6'; Files = @(
        @{ Path = 'MTP/mtp-Qwen4-35B-A3B-Unbound-Q8_0.gguf'; Size = 2005577408
           Sha256 = 'da1e1bd6ea6e8067e565952851714ce7c13bd1bb4f4e6ed40f4b135377cb8d91' }) },
    # The MTPv6 head itself.
    @{ Tags = @('qwen4-mtpv6-src'); Folder = 'Qwen4-MTPv6-source'; Repo = 'Gerombo/Qwen4-35B-A3B-Unbound-MTPv6-BF16'; Rev = '51ad230d42bf70a1240bcdb54b23aae5d9b5af9c'; Files = @(
        @{ Path = 'model-mtp-bf16.safetensors'; Size = 1717253280
           Sha256 = 'd80e30dc20daf71d07193ee8c4c339e42f6e1871b3d5747bee3c6253509418a0' },
        @{ Path = 'config.json'; Size = 3831
           Sha256 = '' },
        @{ Path = 'generation_config.json'; Size = 201
           Sha256 = '' },
        @{ Path = 'tokenizer_config.json'; Size = 7334
           Sha256 = '' },
        @{ Path = 'model.safetensors.index.json'; Size = 149902
           Sha256 = '' }) },
    # DFlash2 drafters for Qwen4: all slower than its built-in MTP drafter. The third one needs a tokenizer first:
    # python scripts\gguf-add-tokenizer.py <drafter> <Qwen4 part 1> <result>
    @{ Tags = @('qwen4-dflash2'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'foobarbif/incoai-Qwen4-35B-A3B-DFlash2-GGUF'; Rev = '7e270957d5d36ccf73e4fce9814a2575bc881e23'; Files = @(
        @{ Path = 'incoai-dflash2-Qwen4-35B-A3B-Q8_0.gguf'; Size = 431124608
           Sha256 = '3e70d2780128a34add6a43692abc4e9dd2bf40bccfdd60b9d603cdd7b23eb21a' }) },
    @{ Tags = @('qwen4-dflash2'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'erythropygia/Qwen4-35B-A3B-DFlash2-llamacpp'; Rev = '0a179e636b74bfeadd19ca0512f4d71e0220bee1'; Files = @(
        @{ Path = 'Qwen4-35B-A3B-DFlash2-llamacpp-BF16.gguf'; Size = 801484480
           Sha256 = 'be4a567d360763bff17e8f05ea40d425a9a790785dc986cf207a3c53c478c591' }) },
    @{ Tags = @('qwen4-dflash2'); Folder = 'Qwen4-35B-A3B-Unbound'; Repo = 'magnitudedev/Qwen4-35B-A3B-GGUF'; Rev = '8cc98e98b3d032819822cb24e6f1c3053e81af16'; Files = @(
        @{ Path = 'Qwen4-35B-A3B-DFlash2-BF16.gguf'; Size = 790364160
           Sha256 = '3e70eb0111259b934391ebe70ce2dbb4a9c59426ced9c1a03dd022c5e6f4729f' }) },
    # Tokenizer for the MTPv6 head: Gerombo's repo has none, and the converter needs one.
    @{ Tags = @('qwen4-mtpv6-src'); Folder = 'Qwen4-MTPv6-source'; Repo = 'nokeepai/Qwen4-35B-A3B-Unbound'; Rev = '0da84d87f50cf834a8bcec7496d6b5f0ebed5306'; Files = @(
        @{ Path = 'tokenizer-compat/tokenizer.json'; Size = 13305274
           Sha256 = 'acfb8b5f1aefe5b6705cb33f4bd82e0525efcd6c26658f26a15397696983262e' }) }
)

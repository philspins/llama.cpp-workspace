# llama.cpp on an NVIDIA GPU (Windows, CUDA)

Scripts for a desktop with an RTX 3080 Ti (12 GB VRAM). They use the **prebuilt** llama.cpp
CUDA release, so no compiler or CUDA Toolkit is needed. Models are downloaded with the shared
`scripts\download-models.ps1`, so to set up another machine copy `nvidia\` and `scripts\` together. For the Intel laptop setup, see
[../intel/SETUP-INTEL.md](../intel/SETUP-INTEL.md).

## Setup

1. Install the latest NVIDIA Game Ready or Studio driver. Check that it works with `nvidia-smi`.
2. If PowerShell blocks scripts: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.
3. Run these from the folder that contains `nvidia\` and `scripts\`:

```powershell
.\nvidia\install-llama.ps1             # latest release, CUDA 12.4 build, into nvidia\bin
.\scripts\download-models.ps1 -Only moe,engram-q8,mmproj-q8   # Qwen4-35B-A3B-Unbound + the files its defaults use, resumable
.\nvidia\launch-qwen.ps1               # OpenAI-compatible server + web UI on port 8080, all network addresses
```

To update llama.cpp, run `install-llama.ps1` again. `nvidia\bin\VERSION.txt` shows the installed tag. Then
`.\scripts\update-llama.ps1` moves the source in `llama.cpp\` (a Git submodule) to the same release. Only
`scripts\make-models.ps1` and source builds need the source; `git submodule update --init` gets it in a fresh clone.
`.\scripts\download-models.ps1` with no arguments lists all model tags; to watch a download, run
`.\scripts\watch-downloads.ps1` in a second window (it shows any file growing in `C:\models`).

Each model has its own folder in `C:\models` (or `$env:LLAMA_MODELS_DIR`), named after the main model, for example
`C:\models\Qwen4-35B-A3B-Unbound`. The scripts look for a file by name in `C:\models` and in its first-level
folders (`Get-ModelPath` in `scripts\model-path.ps1`), so a file may also lie directly in `C:\models`.

## Files

| File | Purpose |
|---|---|
| `common.ps1` | shared helpers: models folder, finds `llama-server.exe`, prints GPU info |
| `install-llama.ps1` | downloads the Windows CUDA release + CUDA runtime DLLs from GitHub into `bin\` |
| `launch-qwen.ps1` | serves Qwen4-35B-A3B-Unbound with the MoE experts split between VRAM and RAM. `-Engram q8` uses the Q8_0 embedding table (download tag `engram-q8`, 20.3 GiB) instead of the IQ4_NL one in part 2. `-Vision q8` loads the vision projector for image input (download tag `mmproj-q8`; on the CPU unless `-VisionOnGpu`) |
| `bench.ps1` | tunes `launch-qwen.ps1`: `-Mode sweep` (server stopped) runs llama-bench over `-CpuMoeLayers`, `-UBatch`, `-Threads` and `-CacheType` and prints the fastest settings that fit `-ServerCtx`; `-Mode server` times real chat requests against the running server. Results in `bench-results\` |
| `find-max-ctx.ps1` | finds the largest `-Ctx` that fits with given settings (default: the sweep's fastest) by starting the real server on port 8090 at candidate sizes and filling each context. Server stopped first |
| `launch-flint.ps1` | serves Flint v1.1 (coding MoE) the way kingjones777's uncensored build does: Unsloth UD-Q4_K_XL, AtomicChat's adapter at 1.0, DFlash2 draft model plus prompt lookup. Download tags `flint`, `flint-lora`, `flint-draft` |
| `launch-inkling.ps1` | serves Inkling 2 Mini 26B Uncensored (MoE, image input) with a few expert layers in RAM and prompt lookup. Download tags `inkling`, `inkling-mmproj` |
| `launch-defiant.ps1` | serves Qwen3.5 9B The Defiant fully on the GPU. Tested, not used by the router (see `docs\model-evaluation-plan.md`). Download tag `defiant` |
| `launch-loyal.ps1` | serves Loyal 6GB (ternary Qwen3.8-27B) fully on the GPU. Needs the patched server from `build-loyal.ps1`. Download tags `loyal`, `loyal-mmproj` (image input) |
| `launch-muse.ps1` | serves Muse Glimmer 1.5 30B Uncensored (dense, image input) fully on the GPU, with its DFlash2 draft model and the vision projector on the CPU. Download tags `muse`, `muse-mmproj`, `muse-draft` |
| `serve-models.ps1` | one llama-server in router mode for Qwen4, Muse, Inkling, Loyal (with the patched build) and a small CPU model, each with its launcher's (or tuned) settings, loaded on demand by model name. Claude Code's model menu switches between them (see `claude-local\README.md`) |
| `build-loyal.ps1` | copies `nvidia\bin`'s llama.cpp release to `build\patched\bin` with `llama.dll` rebuilt from the same release plus the model-side part of Loyal 6GB's patch (the release's own kernels stay). Once `check-patched.ps1` passes every launcher uses it (`$env:LLAMA_CUDA_BIN` overrides). Needs VS 2022 C++ tools, not the CUDA Toolkit |
| `check-patched.ps1` | checks that build: Loyal answers three questions (and reads an image), and Qwen4 runs as fast on it as on the release build |
| `tune-models.ps1` | tunes `launch-flint.ps1`, `launch-loyal.ps1` and `launch-muse.ps1` on the real server (speed, VRAM, context sizes), then runs reasoning benchmarks (`evals\reason-eval.py`) on the tuned settings and on Qwen4 for comparison. Results in `tune-results\` |
| `update-hosts.ps1` | writes a `llama.local <ip>` hosts entry from the active network adapter's IP. Run by the scheduled task below |
| `setup-task.ps1` | registers (or with `-Remove`, deletes) the "Update llama hosts" scheduled task. Run once from an admin PowerShell |

## A name for the server

By default the server listens on 127.0.0.1. To reach it from other machines on the LAN, start it with
`-ListenHost 0.0.0.0` and use its IP, e.g. `http://192.168.1.50:8080`. With DHCP that IP changes, so
instead you can give it a name with a hosts entry:

1. Run `.\nvidia\setup-task.ps1` once from an **admin** PowerShell. It registers a task that runs
   `update-hosts.ps1` at startup and every 5 minutes, so the entry follows the DHCP address.
2. On this machine, open `http://llama.local:8080` (port as configured with `-Port`).

The hosts file only works on the machine it is written on, and only for plain HTTP by name. Other LAN
devices would each need their own entry.

**mDNS alternative:** Windows resolves `<hostname>.local` on the LAN without any setup, so from other
devices you can often just use `http://<computername>.local:8080` (find the name with
`$env:COMPUTERNAME`). Try that first; use the hosts setup only if it does not resolve, for example on
a network where mDNS is blocked.

## Tuning `launch-qwen.ps1` for 12 GB

The model is 26 GiB, but it is a mixture-of-experts model with only ~3B active weights per token.
The script keeps the 10.7 GiB per-layer embedding table on the CPU (read from disk on demand) and
splits the expert weights: the first `-CpuMoeLayers` layers stay in system RAM, the rest go to VRAM.

Measured on an RTX 3080 Ti (12 GB) on 2026-12-17 with `bench.ps1` and `find-max-ctx.ps1`
(results in `bench-results\`). Settings for Claude Code, which are also the launcher's defaults
(so `.\nvidia\launch-qwen.ps1` alone does the same):

```powershell
.\nvidia\launch-qwen.ps1 -Ctx 180224 -CpuMoeLayers 24 -UBatch 2048 -Threads 24 -Parallel 1 -Engram q8 -Vision q8
```

| Setting | Finding |
|---|---|
| `-UBatch 2048` | reads prompts ~2.7x faster than the default 512 (~2,500 vs ~920 tokens/s), for ~1.6 GiB more VRAM |
| `-CpuMoeLayers` | each 2 layers moved to the GPU adds ~3 tokens/s of generation (69 at 26 layers, 81 at 18) and ~0.65 GiB |
| `-Threads 24` | fastest (8: 49, 16: 61, 24: 69 tokens/s) |
| `-CacheType q8_0` | f16 was slower at 32K depth and needs ~2x the KV memory |
| `-Ctx` | context costs ~16 KB of VRAM per token. Largest that leaves 512 MiB free: 176K (180,224) at 24 layers, 208K (212,992) at 26 |

At 24 layers and ~144K tokens of context the server reads prompts at ~1,970 tokens/s and generates
~62 tokens/s. Generation leans on the CPU (the experts kept in system RAM), so benchmark on an idle
machine: `bench.ps1` warns when the CPU is busy. In NVIDIA Control Panel, set "CUDA - Sysmem Fallback
Policy" to "Prefer No Sysmem Fallback" for `llama-server.exe` and `llama-bench.exe`, so running out of
VRAM fails instead of silently spilling into system RAM.

To re-tune (another GPU, driver or model): `.\nvidia\bench.ps1` for speed, then
`.\nvidia\find-max-ctx.ps1 -CpuMoeLayers N` for the context size, with the server stopped.

## Prompt cache and long-context check

- `launch-qwen.ps1 -PromptCache claude-code` with `scripts\prompt-cache.ps1` keeps prompts that were already
  read in files (see `claude-local\README.md`). At ~2,500 tokens/s the shared part of a new session is only
  worth seconds here. The bigger gain is `save` and `restore` around a restart or a model switch: a 144K-token
  conversation takes over a minute to read again. Expect a file of ~16 KB per token plus ~70 MiB per context checkpoint (measured: 475 MiB for 17K tokens, 1,153 MiB for 61K).
- Router mode (`serve-models.ps1`) does this by itself for every model except the small one; `-NoCache` turns it off.
  A watcher per model (`prompt-cache.ps1 watch`) learns the shared part of new sessions and loads it when the model
  starts; it logs to `prompt-cache\claude-code.log` (Qwen4) or `claude-code-<model>.log`.
  Whole conversations stay in `prompt-cache\auto` across model switches and restarts (llama.cpp's experimental
  `--cache-disk`), up to `-CacheDiskMiB` for all models together. Measured on Qwen4 with 90K tokens: ready in 1.1 s
  after a reload instead of 42 s, for ~0.2 s more per turn. The model's own load time stays the same, and a model
  still has to read the part of a conversation it has not seen. Stop the router with Ctrl+C, or conversations that are only in RAM
  are lost. The files have no checksum: if a resumed conversation turns to nonsense, delete `prompt-cache\auto`.
- `evals\longctx-eval.py` checks whether a setting (q8_0 or f16 KV cache, a longer `-Ctx`, the engram table)
  loses details deep in the context: `python evals\longctx-eval.py --tokens 16000,64000,140000`.

## The models of the router, and how to get them

```powershell
.\scripts\download-models.ps1 -Only moe,qwen4-mtp,qwen4-mtpv6-src,engram-q8,mmproj-q8   # Qwen4, two drafter sources, embedding table, images
.\scripts\make-models.ps1 qwen4-mtpv6                                 # puts the MTPv6 drafter into Qwen4; Python packages: see the script
.\scripts\download-models.ps1 -Only muse,muse-mmproj,muse-draft-small
.\scripts\download-models.ps1 -Only inkling,inkling-mmproj
.\scripts\download-models.ps1 -Only loyal,loyal-mmproj,small
.\nvidia\build-loyal.ps1                                                 # for Loyal

# Our tuned settings for 12 GB. Inkling: the launcher defaults.
. .\scripts\model-path.ps1
.\nvidia\serve-models.ps1 -Settings @{
    qwen4 = @{ ModelPath = (Get-ModelPath 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf'); MoeCacheFit = $true; MoeCacheMiB = 5500
               Spec = 'mtp'; SpecDraftMax = 2; CacheType = 'q4_0'; UBatch = 2048; Extra = '--spec-draft-n-ubatch', '512' }
    muse  = @{ DraftModel = (Get-ModelPath 'Glimmer-1.5-30B-DFlash2-309MiB-stock-IQ2_XXS.gguf'); Spec = 'dflash2+ngram'; SpecDraftMax = 2; Ctx = 131072; UBatch = 256; CacheType = 'q8_0'
               Extra = '--spec-draft-sampling', 'probabilistic', '--spec-ngram-mod-n-match', '16', '--spec-ngram-mod-n-min', '32', '--spec-ngram-mod-n-max', '64' }
    loyal = @{ Ctx = 131072; UBatch = 512; Spec = 'none'; CacheType = 'q8_0' }
}
```

The router also reads such settings from `tune-results\<model>-best.json` (not in git), then plain `serve-models.ps1` is enough.

`scripts\make-models.ps1` also has the recipes for the two other files we made and tested: `flint-merged` (Flint with
AtomicChat's adapter merged in, 30 to 72 tokens/s) and `defiant-outq8`. `scripts\models.ps1` has every file we tested, with
its source, revision and checksum, also those we did not keep. The results are in `docs\model-evaluation-plan.md`, the test
scripts in `evals\model-eval\`.

Inkling took the place of Flint in the router on 2026-12-31: 25 against 16 of 38 coding tests and 10 of 10 against 0 of 10
facts found in a 118K-token context, at 76 instead of 70 tokens/s. To serve Flint again, download it and run
`serve-models.ps1 -Models qwen4,muse,flint,loyal,small`.

## Flint v1.1, Loyal 6GB and Muse Glimmer 1.5

The first three candidates to compare with Qwen4 (Flint is no longer in the router). Get them ready, then let `tune-models.ps1` tune and test them:

```powershell
.\scripts\download-models.ps1 -Only flint,flint-lora,flint-draft,loyal,loyal-mmproj   # ~25 GiB
.\scripts\download-models.ps1 -Only muse,muse-mmproj,muse-draft                       # ~14 GiB
.\nvidia\build-loyal.ps1                  # once (and after updating nvidia\bin); needs VS 2022 C++ tools
.\nvidia\check-patched.ps1               # Loyal answers correctly, Qwen4 speed unchanged
.\nvidia\tune-models.ps1 -WaitForGpu      # starts when no llama-server runs; about a day in all
```

- **Flint** (`launch-flint.ps1`) keeps most experts in system RAM like Qwen4. Its defaults follow
  kingjones777's recipe (64K context, `-CpuMoeLayers 38` as a first guess). Its KV cache is small
  (~15 KB per token with q8_0), so long contexts cost little VRAM, but generation slows as the
  context fills.
- **Loyal** (`launch-loyal.ps1`) fits on the GPU whole. It needs the build from `build-loyal.ps1`:
  stock releases don't know its weight rotation mode. That build is the same llama.cpp release as
  `nvidia\bin` plus Loyal's rotation code (its patch's own CUDA kernels are left out: llama.cpp has
  had TQ1_0 kernels since 2026-12-18), so it runs the other models too and Loyal can join
  `serve-models.ps1`. The presence penalty defaults to 0, not the card's 1.5,
  which changes code that has to be repeated exactly. Loyal has no vision projector of its own;
  `-Vision f16` (the default) loads the stock Qwen3.8-27B one. It reads printed words, but often doubles a digit
  of a number (7418 as 74188, 2 of 3 tries on 2026-12-31): don't use it to read numbers.
- **Muse** (`launch-muse.ps1`) is dense: all 52 layers (9.1 GiB) on the GPU, plus the 1.5 GiB DFlash2
  draft model. Its KV cache is small (~7 KiB per token with q8_0), but the drafter leaves little VRAM;
  without it (`-Spec ngram`) there is room for much longer contexts. The 3.6 GiB vision projector
  runs on the CPU. The chat template has no thinking-off mode; Claude Code's effort levels are
  mapped to Muse's (low, medium, high, xhigh).
- **Images:** Qwen4 (`-Vision q8`), Muse and Loyal (`-Vision f16`) take images. Flint is text only:
  no vision model exists for it.
- `tune-models.ps1` tunes each model at the context you plan to serve (`-FlintCtx`, `-LoyalCtx`, `-MuseCtx`),
  measures every size in `-CtxSizes` deep into the context and saves the configuration that fits
  there, then runs `evals\reason-eval.py` (AIME
  2026, MATH-500 and MMLU-Pro subsets) on Flint, Loyal, Muse and Qwen4. `tune-results\report.md` has the
  launcher arguments to use and the accuracy, reasoning length and loop counts side by side.
  `-Models flint -Phases extras` then tries P-core thread pinning, a q4_0 V cache and single expert
  tensors in VRAM on top of Flint's result.

## Notes

- **Do not use `--fit` here.** llama.cpp's automatic fitting refuses to run when `-ot` is set,
  and the embedding override needs `-ot`. For models without such an override, `--fit on` (the
  default when `-ngl` is not given) chooses the GPU/CPU split for you.
- **Build from source** only if you want to patch llama.cpp: install the CUDA Toolkit and VS 2022
  Build Tools, then from the workspace root (the folder that holds `nvidia\` and `llama.cpp\`):
  `cmake -S llama.cpp -B build\ReleaseCUDA -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=86` and
  `cmake --build build\ReleaseCUDA --config Release`. If the bin folder is not
  `build\ReleaseCUDA\bin`, set `$env:LLAMA_CUDA_BIN` to it. `launch-qwen.ps1` finds the binaries.
- The Intel laptop needed a local SYCL patch for this model's BF16 depthwise convolution. CUDA's
  backend already reports BF16 as unsupported for that op and falls back, so stock releases work.

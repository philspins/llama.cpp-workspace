# Work log: llama.cpp on Intel Arc 140T / NPU

Chronological record of what was done to set up this workspace, including dead ends.
The clean, repeatable from-scratch procedure is in [SETUP-INTEL.md](SETUP-INTEL.md).

## 2026-12-05

### 1. Survey of the machine

| Item | Found |
|---|---|
| CPU | Intel Core Ultra 9 285H (Arrow Lake-H) |
| GPU | Intel Arc Pro 140T (iGPU, "16GB" = shared-memory limit), driver 32.0.101.8517 |
| NPU | Intel AI Boost, driver 32.0.100.5540 |
| RAM | 32 GB (shared between CPU, GPU and NPU) |
| Toolchain | Git, CMake, Ninja, Python 3.14, VS 2022 Build Tools 17.14 (+ VS 2026 Build Tools 18.12) |
| Intel SDKs | oneAPI 2026.0 (`C:\Program Files (x86)\Intel\oneAPI`), OpenVINO 2026.1 (`C:\Program Files (x86)\Intel\openvino_2026`) |
| vcpkg | `C:\vcpkg` with `opencl:x64-windows` installed |
| Models | `C:\models` already held DeepSeek-Coder-V2-Lite Q6_K and Qwen2.5-Coder-0.5B Q8_0 |

OpenVINO's Python API enumerates `CPU`, `GPU` (Arc 140T) and `NPU` (AI Boost), so drivers are fine.

### 2. Checking the request against reality

- **"Qwen 3.8 2.7B" does not exist.** Hugging Face `Qwen/` lists Qwen3.8 as 27B, Flash-Next and
  2.4T-A95B only. The intended model was taken to be **Qwen3.8-27B** (architecture `qwen3_5`:
  hybrid Gated-DeltaNet linear attention + full attention every 4th layer). The user chose to set
  up **both** Qwen3.8-27B and a small model (**Qwen3.5-2B**) for speed and NPU testing.
- **Poros (Caistro-Labs/poros) was not used.** It is a streaming *LoRA fine-tuning* engine that
  supports only Linux + NVIDIA (Ampere+) or Apple-silicon Macs ("Windows is not supported").
  Fine-tuning also does not reduce inference memory: what makes a 27B model fit in ~16 GB is
  **GGUF quantization** (4-bit ≈ 13–15 GB). Pre-quantized GGUFs from `unsloth/` were used instead.

### 3. GPU vs NPU: which has more potential?

- Arc 140T: Xe-LPG+ iGPU, XMX engines, ~77 INT8 TOPS, mature llama.cpp support (SYCL, Vulkan, OpenVINO).
- AI Boost NPU: ~13 INT8 TOPS, OpenVINO-only, static shapes, small context (~1K) recommended,
  primary format Q4_0, validated on models up to ~8B.
- Token generation is memory-bandwidth bound and all three devices share the same LPDDR5x, so the
  GPU's advantage is compute (prompt processing) and software maturity. **GPU chosen as the main
  target**; NPU kept as an option for the small model (low power, frees the GPU). Benchmarks below.

### 4. Updating llama.cpp to latest upstream

The workspace was a snapshot (no shared history with upstream), so it was synced file-by-file:

```bash
git remote add upstream https://github.com/ggml-org/llama.cpp.git
git fetch --depth 1 upstream master
# delete tracked files that upstream no longer has (keeping workspace files), then overlay upstream
comm -23 <(git ls-tree -r --name-only HEAD | sort) <(git ls-tree -r --name-only upstream/master | sort) \
  | grep -vx init-llama.ps1 > stale.txt
git rm -q --pathspec-from-file=stale.txt
git checkout upstream/master -- .
```

Result: tree identical to upstream `2ed8d09` (2026-12-06) plus workspace files. Also removed a stale
committed `bin/` install dir and an empty `OpenCL-SDK` gitlink with no `.gitmodules`.
Upstream already contains the **OpenVINO backend** (`ggml/src/ggml-openvino`) and its docs
(`llama.cpp/docs/backend/OPENVINO.md`), and SYCL/Vulkan/OpenVINO all implement `GATED_DELTA_NET` and
`SSM_CONV`, the ops Qwen3.5/3.8 need.

### 5. Workspace scripts (`intel/`)

Kept out of upstream directories so future syncs don't conflict:

- `intel/common.ps1`: locates VS 2022 / oneAPI / OpenVINO and imports their `.bat` environments into PowerShell.
- `intel/build.ps1 -Backend sycl|openvino|vulkan|cpu`: configures and builds into `build\Release<X>`.
- `scripts/download-models.ps1`: resumable model downloads into `C:\models`.
- `intel/run.ps1`: server / cli / bench launcher with per-backend settings.

Problems hit while writing them:

1. `vcvars64.bat` prints "'vswhere.exe' is not recognized" on stderr; harmless but fatal under
   `$ErrorActionPreference='Stop'` → stderr of the env scripts is discarded.
2. oneAPI `setvars.bat` didn't find VS **Build Tools** ("Visual Studio was not found in a standard
   install location") → set `VS2022INSTALLDIR` to the Build Tools path before calling it.
3. `cmd.exe /s /c "call "...(x86)..." args"` quoting broke → write a temp `.cmd` file instead.
4. `setvars.bat` failed with "'vars.bat' is not recognized" because the agent shell had
   `NoDefaultCurrentDirectoryInExePath=1` (setvars does `pushd dir & call vars.bat`) → the temp
   `.cmd` clears that variable. Normal user shells don't set it.
5. Windows PowerShell 5.1 turns native stderr (CMake status lines, curl progress) into error
   records when redirected → `Invoke-Native` helper that checks `$LASTEXITCODE` instead.

### 6. Builds

- **SYCL (JIT)**: first build OK, but the first model load spent 20+ min (CPU-bound) JIT-compiling
  kernels without producing a token, so it was aborted.
- **SYCL (AOT, `-DGGML_SYCL_DEVICE_ARCH=arl-h`)**: added `-SyclArch` to `build.ps1` (default
  `arl-h`). Model load + 64 tokens on the 2B model then took 7 s end to end. `llama-ls-sycl-device`
  shows `[level_zero:gpu:0] Intel Arc Pro 140T GPU (16GB)`, 17608M, driver 1.14.36605.
- **OpenVINO, attempt 1**: `CL/cl2.hpp` not found. Both builds ran in one PowerShell process, so
  the oneAPI env (from the SYCL build) made CMake pick oneAPI's OpenCL.lib/headers. Fix: `build.ps1`
  passes `OpenCL_INCLUDE_DIR`/`OpenCL_LIBRARY` from vcpkg; builds run in fresh processes.
- **OpenVINO, attempt 2**: `'start_time': is not a member of 'ov::ProfilingInfo'`. Installed
  OpenVINO 2026.1 is too old; upstream pins 2026.5 (`.devops/openvino.Dockerfile`). Downloaded the
  2026.5 Windows archive (SHA-256 verified) to `%LOCALAPPDATA%\Programs\OpenVINO\openvino_2026.5`
  and made `common.ps1` prefer it. Build then succeeded.

### 7. OpenVINO device tests

- `GGML_OPENVINO_STATEFUL_EXECUTION` now prints "deprecated ... use stateless execution (the
  default)"; the in-tree `llama.cpp/docs/backend/OPENVINO.md` still recommends it. Removed from `run.ps1`.
- Qwen3.5-2B Q4_0 on **OpenVINO GPU**: `Concat ... Axis 3 out of the tensor rank range [-3, 2]`
  in the linear-attention conv-state (`conv_states_reshaped` / `qkv_mixed_transposed`), so no output.
- Qwen3.5-2B Q4_0 on **NPU**: graph compiled (~80 s), then `ZE_RESULT_ERROR_DEVICE_LOST`.
- Control test with upstream's validated model, Llama-3.2-1B-Instruct Q4_0 (also downloaded to
  `C:\models`): NPU works (4.1 tok/s generation), OpenVINO GPU works (12.3 tok/s). So the NPU/driver
  stack is fine; the OpenVINO backend just doesn't support the Qwen3.5/3.8 hybrid architecture yet.
- 27B on OpenVINO wasn't attempted: unsupported architecture, and IQ4_XS isn't among its supported quants.

### 8. Benchmarks (SYCL)

See SETUP-INTEL.md §8. Qwen3.8-27B IQ4_XS: pp512 80.3 t/s, tg64 2.78 t/s.
Qwen3.5-2B Q4_0: pp512 1061 t/s, tg128 33.2 t/s (GPU); 28.6 t/s generation on CPU.
IQ4_XS is on SYCL's reorder/MMVQ fast path, and the 2B Q4_0 model shows the same ~37 GB/s
effective bandwidth, so the quant type isn't the bottleneck.

## 2026-12-15

### 9. Qwen4-35B-A3B-Unbound (uncensored) on SYCL

- Added `-Only uncensored` to `download-models.ps1` (two split files, 26.2 GiB) and rewrote
  `launch-qwen.ps1` (originally bash syntax) as a PowerShell launcher. Memory split from the GGUF
  tensor index: per_layer_token_embd 10.73 GiB (kept on CPU, `--lazy-mode on`), experts 12.64 GiB
  + other 2.82 GiB on the GPU.
- Startup warning `Flash Attention over K/V rows is assigned to device CPU`: harmless. SYCL's
  FLASH_ATTN_EXT doesn't support K/V row lists (`src[5]`), so the probe disables that fused variant
  and plain flash attention over the unified cache is used.
- **Crash on the first request**: `ggml-sycl/conv2d-dw.cpp:123: GGML_ASSERT((kernel->type == F32 ||
  kernel->type == F16) ...)`. The model's `blk.*.ple_conv1d.weight` is **BF16**, and SYCL's
  `supports_op` returned `true` for every `GGML_OP_CONV_2D_DW`, so the "direct depthwise conv" fused
  probe passed and the real graph hit the assert.
- **Local patch** (`ggml/src/ggml-sycl/ggml-sycl.cpp`, `supports_op`): CONV_2D_DW is now reported
  as supported only for F32/F16 kernels with F32 input/output, matching the kernel's assert. The
  probe then disables the fused conv and qwen4exp uses its im2col + mul_mat fallback. **Re-check
  after each upstream sync**: the overlay will overwrite this file. Drop the patch if upstream
  has fixed it; otherwise re-apply it. (Dropped on 2026-12-31: upstream fixed it in #34391.)
- **System RAM exhausted / UI freezes during load** with `--load-mode mmap`. On Windows,
  `llama_mmap::unmap_fragment` is a no-op (`src/llama-mmap.cpp`), so the ~15.5 GiB of GPU-bound weights
  stays mapped after being copied into GPU memory, which on an iGPU is also system RAM: up to ~31 GiB
  plus Windows on a 32 GB machine. `launch-qwen.ps1` now defaults to `--load-mode dio` (direct I/O,
  `FILE_FLAG_NO_BUFFERING`). `--lazy-mode on` still maps the PLE table on its own
  (`from_mapping = use_mmap || lazy.has(cur)` in `llama-model-loader.cpp`), and explicit `on` isn't
  downgraded the way `auto` is without mmap. Expected peak ~17 GiB + OS; `-LoadMode mmap` restores the old behaviour.
- **Verified after the patch + `--load-mode dio`**: healthy ~21 s after launch; log shows
  `direct depthwise conv not supported, set to disabled` (fallback path in use). llama-server peaked
  at 17.6 GiB private / ~16.0 GiB GPU shared memory and stayed flat through generation, with no freeze.
  System available RAM went 19.4 → 3.8 GiB (Windows + apps used ~12 GiB beforehand).
  Test chat: 289 tokens at **3.48 tok/s** generation, prompt 17.5 t/s (short prompt), answer correct.

## 2026-12-15 / 12-16: Q8_0 engram table, chat-template check, Claude Code via the local model

- **Part 2 of the Qwen4 download is the engram (per-layer embedding) table at IQ4_NL.** The publisher
  also ships standalone tables (`engram/` in the HF repo). `launch-qwen.ps1 -Engram q8` loads part 1 plus
  the 20.3 GiB Q8_0 table via `--ple`; the loader skips part 2 (`llama-model-loader.cpp`: a PLE-only extra
  shard overrides the in-model tensor). It stays CPU-side and lazily read, so it needs no GPU memory.
  Download with `scripts\download-models.ps1 -Only engram-q8 -Verify`; watch with `scripts\watch-downloads.ps1`.
  **Not benchmarked yet**: the claim that Q8_0 prefill speed equals IQ4_NL from NVMe, and that coherence
  improves, is untested here.
- **Don't run two downloads of the same file.** Both use `curl -C -` on the same path, so the writes
  interleave: the file ended up 117 MiB too big and failed its checksum. Delete it and download once.
- **Chat template check** (after JFrog's "Agent Takeout" report on a repackaged Qwen4 GGUF whose chat
  template forced a shell tool call): only part 1 carries a template (part 2 and the engram table hold one
  tensor and three split fields). Its `tokenizer.chat_template` has none of the report's indicators and is
  identical, apart from CRLF line endings, to the official `Qwen/Qwen4-35B-A3B`
  `tokenizer-compat/chat_template.jinja` and to bartowski's GGUF. No Crashpad files, Run key, scheduled
  task or processes on this machine. The weights can't carry code; the template is the only text path.
- **Claude Code against the local server** lives in `claude-local/` (see its README): `use-model.ps1`
  switches a repo between live Claude and the local model, `start-local-model.ps1` starts the server.
  Verified that its `.claude/settings.json` applies to sessions started in `claude-local/` and not in the
  repo root. Claude Code warns that it doesn't recognize the model name `local` and assumes a 1M-token
  context window, which is larger than the server's `--ctx-size`.

## 2026-12-25

### Hybrid CLS-v2 review (Symbolia-Assurance/hybrid-cls-v2, v0.6.1)

A PyTorch research project that replaces the KV cache of a Qwen4-35B-A3B variant with a small fixed-size
state: a LoRA trained on the prompt while it is read, plus ~1,300 selected prompt tokens. **The engine was not
adopted**, on either machine:

- **Memory:** in its own `l40s_low_vram_v061_results.json`, the low-memory mode peaks at 23.4 GiB while
  reading a 16K prompt. This laptop addresses ~16 GiB, the RTX 3080 Ti has 12. The normal KV cache peaked at
  21.5 GiB in the same file, so that mode does not lower the peak at that length.
- **Speed:** the same run reads prompts at 348 tokens/s against 5,115 with the normal cache.
- **Quality:** on real code it recovers ~59% of what the context gives the model (its Suite F). The 100% scores are
  for planted facts such as `MK-...` codes, which its default mode finds with regexes, or count a fallback to the
  full prompt as a success. Claude Code needs the exact text of files.
- **Fit:** it needs backward passes through Hugging Face weights. llama.cpp can't do that with our GGUFs.
- **Licence:** "MIT + NO CLAUDE" (MITNC-1.0). It excludes Anthropic, allows independent users their own tools,
  and must be passed on with any derived work. No code or text was copied from it.

What was taken from it, as ideas, for both setups:

- Read a prompt once and reuse the state: `scripts/prompt-cache.ps1` and `-PromptCache`, built on llama-server's
  own slot files. State is exact, not compressed, and is refused when it was made with another model.
- Test pairs that differ in one character, and a no-document control: `evals/longctx-eval.py`.

Tested on this laptop with Qwen3.5-2B and the prebuilt Vulkan release b13718, because this checkout has no SYCL
build and too little RAM was free for Qwen4. Results are in `claude-local/README.md`.

## 2026-12-26

### Qwen4: Vulkan, f16 cache and speculative decoding are the new defaults

Measured with `bench.ps1` on this laptop, plugged in, `build\ReleaseVulkan` and `build\ReleaseSYCL`, IQ4_NL table, batch 512.
Tokens/s with an empty context / 16K deep:

| Setup | Reading | Writing |
|---|---|---|
| Vulkan, f16 cache, power mode "Best power efficiency" (22:15) | 322 / 231 | 15.4 / 13.6 |
| Vulkan, f16 cache, power mode "Best performance" (22:03) | 278 / 153 | 12.6 / 10.7 |
| Vulkan, f16 cache, before a restart (20:06) | 369 / 269 | 15.3 / 14.5 |
| Vulkan, q8_0 cache (20:06) | 335 / 71 | 14.9 / 12.5 |
| SYCL, q8_0 cache, 14 threads (2026-12-17) | 163 / 147 | 4.2 / 3.8 |

- **Power mode:** "Best performance" is the slower one for this model. A likely reason, not measured: the CPU and the
  iGPU share one power budget. The remaining ~14% to the 20:06 run is not explained.
- **Batch:** 1024 and 2048 ran short of RAM at 16K depth (1856 and 919 MiB free when stopped). **Threads:** 8 is about the same as
  the default, 4 is clearly slower.
- **Context without speculative decoding:** 49152 fits (peak GPU 17847 MiB), reading 161 tokens/s and writing 12.4 when full.
- **GPU limit:** Vulkan reports 18343 MiB. The scripts assumed 16384 for every backend, so `bench.ps1` rejected all f16
  settings as too big. `-GpuLimitMiB` now follows `-Backend`.

Speculative decoding on the real server (32K context, 260 tokens written, temperature 0, one run each). The first four
rows are from the "Best performance" mode, the last two from "Best power efficiency". "File edit" prints a file again with small changes, which is
close to the best case for `ngram-mod`:

| Setting | New code | File edit | Reading 1,321 tokens |
|---|---|---|---|
| off (2 runs) | 12.0-13.9 | 13.4-13.9 | 209-226 |
| `draft-mtp`, 2 tokens ahead (3 ahead: 15.0 and 20.0) | 17.0 | 22.7 | 156 |
| `ngram-mod` | 13.2 | 50.5 | 217 |
| both | 18.8 | 49.2 | 191 |
| off | 14.8 | 14.6 | 239 |
| **both** | **21.9** | **63.5** | 209 |

Checks of the new defaults on the real server:

- **Full 32K context:** works (32,688 tokens read at 189 tokens/s, then writing 19.2 tokens/s; 13.4 without speculative
  decoding). Peak GPU memory is 18176 of 18343 MiB, so there is almost no room for other GPU apps, and `find-max-ctx.ps1`
  reports "too little headroom". `-Spec ngram` frees about 760 MiB.
- **SYCL:** the MTP layer runs out of device memory at 32K context, so `-Spec` defaults to `none` with `-Backend sycl`.
- **Prompt cache:** with made-up sessions, a new session after a restart read 856 tokens in 5.6 s instead of 4,525 in
  21.7 s and gave the same answer. The file (303 MiB for 3,673 tokens) includes the MTP state.

## 2026-12-27

### Review of `hkv_cuda_l4` (Symbolia-Assurance/hybrid-cls-v2, v1.1.0)

A PyTorch and CUDA engine that keeps the K/V of Qwen4's 10 full-attention layers on an NVMe drive and loads only the blocks
that the model's own indexer picks. **It was not adopted and no code was copied:**

- **It does not run here:** it needs Linux, CUDA and 21-24 GiB of VRAM, because the weights stay on the GPU.
- **Slower than what we have:** it writes 8-9 tokens/s on an L40S. Its own accuracy target failed (cosine 0.976, target 0.998).
- **Its main idea is already in llama.cpp:** attention over the picked rows only (PR 33007), and the K/V in a mapped file
  (`--kv-offload-dir`, PR 34174). The file mode is refused on Windows. PR 33774 (open) keeps the K/V in system RAM and is
  tested on Windows, for CUDA only.

| Part | Verdict |
|---|---|
| One file with the whole session state | same as our prompt cache (`-PromptCache`) |
| `update_diff()`: swap an edited file inside a context that was already read | not needed, Claude Code appends edits and does not change earlier text. Tested with two questions per run |
| `compactor.py`: shorten base64, hex and minified lines | not worth it, 2 lines or 0.37% of the tool output in this workspace's sessions |
| Reading only the picked rows on the Arc GPU | slower, see below |

**Row lists on the Arc 140T:** upstream added the missing Vulkan step (PR 34421, after our sync). In build b13718 at 12K depth it
reads 163 tokens/s with row lists and 200 without. One list serves 8 tokens and holds up to 16K cells, so below that depth nothing is
skipped. **After the next upstream sync, set `LLAMA_KV_ROWS_DISABLE=1` on this laptop, or measure again.**

### Vulkan patches: fast q8_0 cache, and a crash fix

**1. q8_0 cache.** Ported PR 34246 (the fast Intel attention kernel also reads a quantized cache) and allowed it on Xe1 GPUs such as
the 140T, which upstream excludes. Tokens/s at 16K depth:

| Cache | Reading | Writing |
|---|---|---|
| f16 | 271 | 14.4 |
| q8_0, before | 71 | 12.5 |
| q8_0, patched | 255 | 12.8 |

On the final build all 5,579 `FLASH_ATTN_EXT` cases of `test-backend-ops` pass. Split by `-p` into 5 parallel runs they take 90 seconds
instead of more than 7 minutes.

**2. Crash when switching conversations.** With the defaults of 2026-12-26 the server died with `ErrorOutOfDeviceMemory` when a second
prompt followed a long one (17K tokens was enough). It saves the old conversation first, and the Vulkan backend allocated
a transfer buffer as large as that whole state (~500 MiB). The buffer is now at most 64 MiB on GPUs that share system RAM. Tested with
f16 at 32K: 31K tokens, then 17K, then 2K, then the first again, which took 0.9 s instead of 121 s. All answers were right.

**3. `launch-qwen.ps1 -CacheRam 2048`.** The server keeps set-aside conversations in RAM, about 0.7-1.1 GB for a long one. Its default limit
of 8 GB is more than this machine has free with the model loaded.

**What q8_0 is good for:** a 48K context (`-CacheType q8_0 -Ctx 49152`) starts with 17220 MiB of GPU memory, against 17290 for 32K with f16, with
speculative decoding on in both. The peak with a full context was 18145 of 18343 MiB. Reading 47K tokens took 208 s, and switching to another conversation and back
worked. `evals/longctx-eval.py` at 14K tokens scored 10/10 values and 10/10 one-character pairs with both cache types. f16 stays the default at 32K because it
writes ~10% faster.

**After an upstream sync:** PR 34246 is then included. Check whether these two still need to be applied again: the
`xe_fa_usage && !xe_fa_decode` condition in `ggml-vulkan.cpp`, and the 64 MiB limit in `ggml_vk_staging_size_n` (`ggml-vulkan-buffers.cpp`).

## 2026-12-31

- `llama.cpp/` is now a Git submodule at release b13732 instead of a copy of the files. The copy was upstream `5303dd9`
  (2026-12-11) plus the SYCL patch and some files upstream had deleted. `scripts\update-llama.ps1` moves it to
  another release. The overlay steps above are history.
- Upstream's `.github` folder is no longer copied to the workspace root.
- Checked against b13732: PR 34246 is in it. The other two Vulkan changes of 2026-12-27 are not, so they are now patch files in
  `intel/patches/`, which `intel\build.ps1` applies for the build. They compile on the desktop, but were not built or
  measured on the laptop yet. The extra
  `test-backend-ops` cases were not carried over (they are in commit 65b90ec).

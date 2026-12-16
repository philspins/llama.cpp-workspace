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
(`docs/backend/OPENVINO.md`), and SYCL/Vulkan/OpenVINO all implement `GATED_DELTA_NET` and
`SSM_CONV`, the ops Qwen3.5/3.8 need.

### 5. Workspace scripts (`intel/`)

Kept out of upstream directories so future syncs don't conflict:

- `intel/common.ps1`: locates VS 2022 / oneAPI / OpenVINO and imports their `.bat` environments into PowerShell.
- `intel/build.ps1 -Backend sycl|openvino|vulkan|cpu`: configures and builds into `build\Release<X>`.
- `intel/download-models.ps1`: resumable model downloads into `C:\models`.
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
  default)"; the in-tree `docs/backend/OPENVINO.md` still recommends it. Removed from `run.ps1`.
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
  has fixed it; otherwise re-apply it.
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
  Download with `intel\download-models.ps1 -Only engram-q8 -Verify`; watch with `intel\watch-download.ps1`.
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

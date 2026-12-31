# llama.cpp on an Intel Core Ultra laptop (Arc 140T iGPU + AI Boost NPU): setup from scratch

This guide rebuilds this workspace on a clean Windows 11 machine and runs **Qwen3.8-27B** (main
model) and **Qwen3.5-2B** (small/fast model) locally with llama.cpp on the Intel Arc iGPU.
It also builds the OpenVINO backend for the NPU, and says what currently works there.

Reference machine: Lenovo, Intel Core Ultra 9 285H (Arrow Lake-H), Intel Arc Pro 140T iGPU,
Intel AI Boost NPU, 32 GB RAM, Windows 11 Pro 26200. A chronological log of how this was worked
out, including dead ends, is in [WORKLOG.md](WORKLOG.md).

---

## 0. Summary: what runs where

| | Arc 140T GPU, **SYCL** | Arc 140T GPU, OpenVINO | AI Boost NPU, OpenVINO |
|---|---|---|---|
| Qwen3.8-27B (UD-IQ4_XS, 13.4 GB) | ✅ **recommended** | ❌ arch + quant unsupported | ❌ too big / unsupported |
| Qwen3.5-2B (Q4_0) | ✅ **recommended** | ❌ fails (Gated-DeltaNet conv op) | ❌ fails (device lost) |
| Llama-3.2-1B (Q4_0), reference | ✅ | ✅ | ✅ (slowest) |

**Use the GPU via SYCL**, except for Qwen4-35B-A3B: that one is much faster with Vulkan, the default of
`launch-qwen.ps1` ([section 7b](#7b-tune-the-qwen4-server-settings-igpu)). The NPU (~13 TOPS) has roughly a sixth of the GPU's compute
(~77 TOPS), shares the same memory bandwidth, and only works through OpenVINO. As of upstream
llama.cpp `2ed8d09` (2026-12-06), OpenVINO cannot run the Qwen3.5/3.8 hybrid architecture.
Measured numbers are in [section 8](#8-benchmarks).

### About the model and Poros

- There is no "Qwen 3.8 2.7B". The Qwen3.8 release is **27B** dense (plus Flash-Next and
  2.4T-A95B MoE models). The closest small models are Qwen3.5-0.8B/2B/4B/9B.
- [Caistro-Labs/poros](https://github.com/Caistro-Labs/poros) is a streaming **LoRA
  fine-tuning** engine for Linux + NVIDIA or Apple-silicon Macs (no Windows support). It changes
  what a model has learned, not how much memory it needs to run. A 27B model fits in ~16 GB
  through **quantization** (a 4-bit GGUF is ~13–15 GB), so this guide uses pre-quantized GGUFs.
  To fine-tune later, run Poros on a Linux/NVIDIA or Mac machine, `poros export --format merged`,
  then convert with `convert_hf_to_gguf.py` and quantize with `llama-quantize` (section 9).

---

## 1. Drivers

Install the latest drivers from Intel (Intel Driver & Support Assistant installs both):

- **Arc GPU driver**: tested with 32.0.101.8517.
- **NPU driver** ("Intel AI Boost"): tested with 32.0.100.5540.

Check in PowerShell:

```powershell
Get-CimInstance Win32_VideoController | Format-List Name, DriverVersion
Get-PnpDevice -FriendlyName 'Intel(R) AI Boost' | Format-List FriendlyName, Status
```

Optional: on Core Ultra laptops, **Intel Graphics Software → Performance → Shared GPU Memory
Override** raises how much system RAM the iGPU may use. The default (~half of RAM, i.e. ~16 GB
on a 32 GB machine) is enough for the 27B IQ4_XS model at 8K context.

## 2. Build tools

```powershell
winget install Git.Git
winget install Kitware.CMake
winget install Ninja-build.Ninja
winget install Python.Python.3.12        # any 3.10+; only needed for model conversion tools
```

**Visual Studio 2022 Build Tools** with the **"Desktop development with C++"** workload
(MSVC + Windows SDK): <https://aka.ms/vs/17/release/vs_BuildTools.exe>.
The scripts look for `vcvars64.bat` under `...\Microsoft Visual Studio\2022\{BuildTools,Community,Professional,Enterprise}`.

## 3. Intel SDKs

### 3a. Intel oneAPI Base Toolkit (for the SYCL GPU backend), required

Install the **Intel oneAPI Base Toolkit** for Windows (2026.0 tested; it provides the `icx` compiler,
oneMKL, oneDNN and the SYCL runtime): <https://www.intel.com/content/www/us/en/developer/tools/oneapi/base-toolkit-download.html>.
Default location `C:\Program Files (x86)\Intel\oneAPI`.

### 3b. OpenVINO 2026.5 + OpenCL (for the NPU / OpenVINO backend), optional

llama.cpp's OpenVINO backend tracks recent OpenVINO releases. Upstream pins the version in
`.devops/openvino.Dockerfile` (2026.5 at the time of writing). **OpenVINO 2026.1 does not
compile it** (`'start_time': is not a member of 'ov::ProfilingInfo'`).
Install the archive (no admin needed) and verify its checksum:

```powershell
$ver  = '2026.5'
$full = '2026.5.0.23836.73088206582'
$dest = "$env:LOCALAPPDATA\Programs\OpenVINO"
$zip  = "$env:TEMP\openvino_$full.zip"
$url  = "https://storage.openvinotoolkit.org/repositories/openvino/packages/$ver/windows/openvino_toolkit_windows_${full}_x86_64.zip"
curl.exe -L -o $zip $url
(Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
curl.exe -sL "$url.sha256"                          # the two hashes must match
New-Item -ItemType Directory -Force $dest | Out-Null
Expand-Archive $zip -DestinationPath $dest
Rename-Item "$dest\openvino_toolkit_windows_${full}_x86_64" "openvino_$ver"
Remove-Item $zip
```

The scripts look for `%LOCALAPPDATA%\Programs\OpenVINO\openvino_2026.5` first. Set
`$env:OPENVINO_ROOT` to use another location.

The OpenVINO backend also needs the OpenCL headers (including `CL/cl2.hpp`) from vcpkg:

```powershell
cd C:\
git clone https://github.com/microsoft/vcpkg
cd vcpkg
.\bootstrap-vcpkg.bat
.\vcpkg install opencl
```

## 4. Get the source

```powershell
git clone --recurse-submodules https://github.com/philspins/llama.cpp-workspace.git C:\Users\<you>\code\llama.cpp-workspace
cd C:\Users\<you>\code\llama.cpp-workspace
```

In a clone from before 2026-12-31, or one made without `--recurse-submodules`, run `git pull` and then
`git submodule update --init`.

The workspace is upstream llama.cpp (the submodule `llama.cpp\`, at a pinned release) plus these files:

| File | Purpose |
|---|---|
| `intel/SETUP-INTEL.md` | this guide |
| `intel/init-llama.ps1` | one-command start of the 27B server on the GPU (port 9000) |
| `intel/launch-qwen.ps1` | server for Qwen4-35B-A3B-Unbound on the GPU (port 8080), `-Backend vulkan\|sycl` |
| `intel/common.ps1` | finds VS / oneAPI / OpenVINO and loads their environments into PowerShell |
| `intel/build.ps1` | builds a backend: `-Backend sycl\|openvino\|vulkan\|cpu` |
| `intel/patches/` | our changes to llama.cpp (Vulkan), applied by `build.ps1` during the build |
| `scripts/download-models.ps1` | downloads the GGUF models to `C:\models` (shared with `nvidia/`; model list in `scripts/models.ps1`) |
| `scripts/watch-downloads.ps1` | live progress of any download into `C:\models` |
| `intel/run.ps1` | runs server / cli / bench on a chosen backend and device |
| `intel/WORKLOG.md` | how this was set up, with problems and fixes |
| `nvidia/` | scripts for an NVIDIA GPU (CUDA); see `nvidia/README.md` |

### Updating to the latest upstream llama.cpp later

```powershell
.\scripts\update-llama.ps1 -Tag b13732      # any release from https://github.com/ggml-org/llama.cpp/releases
```

Then rebuild (`-Clean` recommended), re-check the OpenVINO version pinned in
`llama.cpp/.devops/openvino.Dockerfile`, test, and commit the new version. Our SYCL patch for BF16 depthwise
convolutions is gone: upstream fixed that crash (#34391). Not tested on the laptop yet.

If `build.ps1` says that a patch in `intel/patches/` does not fit, check whether upstream has the change now: delete the
patch if so, else redo it. Since b13718 llama.cpp reads only the attention rows it needs, which was slower on the Arc 140T:
set `$env:LLAMA_KV_ROWS_DISABLE = '1'` before starting the server, or measure again (WORKLOG.md, 2026-12-27).

## 5. Build

Run from a **normal PowerShell** window in the workspace root. The scripts load the Visual
Studio, oneAPI and OpenVINO environments themselves, so no "Developer Command Prompt" is needed.
If script execution is blocked, run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` first.

```powershell
# Arc GPU via SYCL (main backend). ~15-25 min: kernels are compiled ahead-of-time for Arrow Lake-H.
.\intel\build.ps1 -Backend sycl

# Vulkan backend, for Qwen4 (launch-qwen.ps1 uses it by default). Needs the Vulkan SDK:
#   winget install KhronosGroup.VulkanSDK   (then open a new PowerShell window)
.\intel\build.ps1 -Backend vulkan

# Optional: OpenVINO backend (GPU / NPU / CPU). ~5 min. Use a NEW PowerShell window (see note).
.\intel\build.ps1 -Backend openvino
```

Outputs: `build\ReleaseSYCL\bin\`, `build\ReleaseVulkan\bin\` and `build\ReleaseOV\bin\`.

Notes:

- **`-SyclArch arl-h` (default) matters.** It compiles the SYCL kernels ahead-of-time for Arrow
  Lake-H (Arc 140T/130T). A JIT build (`-SyclArch ''`) is portable, but its first model load
  spent 20+ minutes JIT-compiling kernels before any token appeared. For other Intel GPUs, pick
  the matching target (e.g. `lnl-m` Lunar Lake, `mtl-h` Meteor Lake, `bmg-g21` Arc B580).
- Build each backend in a **fresh PowerShell process**. If the oneAPI environment is already
  loaded, CMake may pick oneAPI's OpenCL (no `cl2.hpp`). `build.ps1` pins vcpkg's OpenCL to
  prevent this, but a fresh shell is still the cleanest.
- `-Clean` deletes the build directory first.

Check that the GPU is visible to SYCL:

```powershell
. .\intel\common.ps1; Use-OneApiEnv
.\build\ReleaseSYCL\bin\llama-ls-sycl-device.exe
# expect: [level_zero:gpu:0] Intel Arc Pro 140T GPU (16GB) ... 17608M
```

## 6. Download models

```powershell
.\scripts\download-models.ps1 -Only dense,small   # resumable; no arguments lists every tag
```

| Model | File | Size | Source |
|---|---|---|---|
| Qwen3.8-27B (`-Only dense`, older name `big`) | `Qwen3.8-27B-UD-IQ4_XS.gguf` | 13.4 GiB | `unsloth/Qwen3.8-27B-GGUF` |
| Qwen3.5-2B (`-Only small`) | `Qwen3.5-2B-Q4_0.gguf` | 1.1 GiB | `unsloth/Qwen3.5-2B-GGUF` |
| Qwen4-35B-A3B-Unbound (optional, `-Only moe`, older name `uncensored`) | `Qwen4-35B-A3B-Unbound-RCO-IQ3_S-0000{1,2}-of-00002.gguf` | 26.2 GiB (2 parts) | `nokeepai/Qwen4-35B-A3B-Unbound-GGUF` |
| Q8_0 engram table for it (optional, `-Only engram-q8`) | `Qwen4-35B-A3B-Unbound-engram-Q8_0.gguf_file` | 20.3 GiB | same repo, `engram/` |
| Flint v1.1 (optional, `-Only flint-iq3` or `-Only flint-q2`) | `flint-v1.1-UD-IQ3_XXS.gguf` / `flint-v1.1-UD-Q2_K_XL.gguf` | 13.6 / 12.7 GiB | `unsloth/flint-v1.1-GGUF` |

Files that are already complete are skipped, and each file this run downloads is checked against
the publisher's SHA-256 (`-Verify` checks the complete ones too). The same script and model list
(`scripts\models.ps1`) serve the NVIDIA setup. To watch progress, run `.\scripts\watch-downloads.ps1`
in a second window: it shows every file growing in `C:\models`, including downloads by other tools.

Part 2 of the Qwen4 model is only the per-layer embedding ("engram") table, at IQ4_NL. `.\intel\launch-qwen.ps1 -Engram q8`
swaps in the higher-precision Q8_0 table with `--ple`. llama.cpp then skips part 2, so both can stay
in `C:\models`. The table is CPU-side and read lazily from disk, so it costs disk space, not GPU memory.

Run the uncensored model with `.\intel\launch-qwen.ps1`: its 10.7 GiB per-layer
embedding table stays on the CPU and is read from disk on demand, and the other ~15.5 GiB goes on the
GPU. llama-server then uses ~18 GiB of RAM, so close Visual Studio, Unity and heavy browsers first.
It uses `--load-mode dio`, because with mmap Windows keeps those weights in RAM twice during load and
a 32 GB machine freezes. With `-Backend sycl` it also needs the local SYCL `CONV_2D_DW` patch described in
[WORKLOG.md](WORKLOG.md) (2026-12-15). Load it by passing the `-00001-of-00002` file;
llama.cpp picks up part 2 from the same folder.

Why these quants: the 140T can address ~16–17.6 GB. IQ4_XS is the best 27B quant that leaves room
for an 8K KV cache and compute buffers (Q4_K_M at 15.4 GiB is too tight). If you need longer
context, use `UD-Q3_K_XL` (12.2 GiB). Q4_0 is used for the 2B because it is the format both the
GPU and NPU paths support best.

Models go to `C:\models` by default, in a folder per model; set `$env:LLAMA_MODELS_DIR` to change that.

## 7. Run

```powershell
# OpenAI-compatible server + web UI on http://localhost:9000 with Qwen3.8-27B on the GPU
.\intel\init-llama.ps1
#   same as: .\intel\run.ps1 -Mode server -Model big -Backend sycl

# Small, fast model instead
.\intel\init-llama.ps1 -Model small

# Interactive terminal chat
.\intel\run.ps1 -Mode cli -Model big
.\intel\run.ps1 -Mode cli -Model small

# Benchmark
.\intel\run.ps1 -Mode bench -Model small

# Any other GGUF, custom context, extra llama.cpp flags
.\intel\run.ps1 -Model C:\models\foo.gguf -Ctx 4096 -Extra '--temp','0.6'

# NPU / OpenVINO (works for e.g. Llama-3.2-1B Q4_0; NOT for Qwen3.5/3.8 yet)
.\intel\run.ps1 -Mode cli -Backend openvino -Device NPU -Model C:\models\Llama-3.2-1B-Instruct-Q4_0.gguf
```

Defaults set by `run.ps1`: SYCL limited to the Level Zero GPU (`ONEAPI_DEVICE_SELECTOR=level_zero:0`);
all layers offloaded (`-ngl 99`); context 8192 for the 27B model, 16384 for the 2B, 1024 on NPU;
one server slot (`-np 1`); `--jinja` chat templates. Qwen3.5/3.8 are reasoning models and output a
`<think>` block before the answer.

Test the server:

```powershell
curl.exe http://localhost:9000/health
curl.exe http://localhost:9000/v1/chat/completions -H "Content-Type: application/json" `
  -d '{\"messages\":[{\"role\":\"user\",\"content\":\"Say hello in five words.\"}],\"max_tokens\":200}'
```

### 7b. Tune the Qwen4 server settings (iGPU)

The defaults of `launch-qwen.ps1` are the fastest settings measured here (2026-12-26): Vulkan, f16 KV cache, 32K context,
one slot, and speculative decoding with `ngram-mod` plus the model's own MTP layer (`-Spec both`). In tokens/s:

| | Reading, empty / 16K deep | Writing, empty / 16K deep |
|---|---|---|
| Vulkan, f16 cache | 322 / 231 | 15.4 / 13.6 |
| Vulkan, q8_0 cache (with the local patch of 2026-12-27) | 335 / 255 | 14.9 / 12.8 |
| SYCL, q8_0 cache | 163 / 147 | 4.2 / 3.8 |

`-Spec both` then writes new code about 1.5x faster (14.8 -> 21.9) and repeated text such as file edits up to about 4x
faster, and reads about 13% slower. The MTP layer takes ~760 MiB of GPU memory. With a full 32K context the peak was 18176 of
18343 MiB, so close browsers and other apps that use the GPU, or use `-Spec ngram`.
`-Backend sycl` runs without speculative decoding by default, because the MTP layer does not fit there.

**For a 48K context use `-CacheType q8_0 -Ctx 49152`.** It needs the same GPU memory as 32K with f16, keeps speculative decoding, and
writes about 10% slower. A 47K-token prompt takes about 3.5 minutes to read.

**Several conversations:** when another one starts, the server keeps the old one in RAM (~0.7-1.1 GB for a long one), so going back to it takes
a second instead of minutes. `-CacheRam` (default 2048 MiB) limits that. Builds from before 2026-12-27 crash at this point: rebuild with
`.\intel\build.ps1 -Backend vulkan`.

**Set the Windows power mode to "Best power efficiency"** (Settings > System > Power). "Best performance" made this model
read 13-34% slower and write 9-21% slower. All tests are in [WORKLOG.md](WORKLOG.md) (2026-12-26 and 2026-12-27).

To measure again after a driver, model or llama.cpp update:

Close other heavy apps first (free RAM matters: the iGPU's memory *is* system RAM) and stop any
`llama-server`. Results go to `intel\bench-results\` (git-ignored). Both scripts stop a test if free RAM
falls below `-MinFreeRamMiB` (default 1500), because running out of RAM froze this PC before.

```powershell
.\intel\bench.ps1 -DryRun                    # show the llama-bench commands, run nothing
.\intel\bench.ps1                            # sweep -CpuMoeLayers, -UBatch, -Threads, -CacheType; prints the winner
.\intel\find-max-ctx.ps1 -CpuMoeLayers <n> -UBatch <n> -Threads <n>   # largest -Ctx that fits with those
.\intel\launch-qwen.ps1 -Ctx <n> -CpuMoeLayers <n> -UBatch <n> -Threads <n>
.\intel\bench.ps1 -Backend sycl -Stages kv    # the same model on the SYCL build
.\intel\bench.ps1 -Mode server               # confirm with the running server (prompt speed, cache reuse)
```

These mirror `nvidia\bench.ps1` and `nvidia\find-max-ctx.ps1`, with GPU memory read from the Windows
"GPU Adapter Memory / Shared Usage" counter instead of `nvidia-smi`, and the limit set by
`-GpuLimitMiB` (18343 with Vulkan, 16384 with SYCL) rather than a VRAM size. `bench.ps1` can't measure
speculative decoding except with `-Mode server`; `find-max-ctx.ps1` includes it (`-Spec`). The sweep's KV-memory projection is an estimate;
`find-max-ctx.ps1` measures the real server.

### 7c. Prompt cache and long-context check

Reading Claude Code's ~20K-token prompt takes over a minute and a half on this iGPU, for every new session. Start
Qwen4 with `-PromptCache claude-code` and set it up once with `scripts\prompt-cache.ps1 learn` to skip the part
all sessions share (steps in [../claude-local/README.md](../claude-local/README.md)).

To see whether a setting loses details in long prompts, run `python evals\longctx-eval.py --tokens 8000` against
the running server. Each length is read twice, so 8000 takes about two minutes with Qwen4.

## 8. Benchmarks

Measured 2026-12-05 on the reference machine (plugged in), upstream `2ed8d09`, SYCL AOT build
(`arl-h`, `GGML_SYCL_F16=ON`), oneAPI 2026.0, GPU driver 32.0.101.8517.
`pp512` = prompt processing (tokens/s), `tg` = generation (tokens/s).

**llama-bench, SYCL build:**

| Model | Size | Placement | pp512 t/s | tg t/s |
|---|---|---|---|---|
| Qwen3.8-27B UD-IQ4_XS | 13.36 GiB | GPU (`-ngl 99`) | **80.3** | **2.78** (tg64) |
| Qwen3.5-2B Q4_0 | 1.12 GiB | GPU (`-ngl 99`) | **1061** | **33.2** (tg128) |
| Qwen3.5-2B Q4_0 | 1.12 GiB | weights in CPU RAM (`-ngl 0`)¹ | 581 | 28.6 (tg128) |

¹ With `-ngl 0` the SYCL build can still offload large prompt batches to the GPU, so this
`pp512` is not a pure CPU number. Generation runs on the CPU.

**llama-completion, OpenVINO backend, Llama-3.2-1B Q4_0 (reference model, since Qwen3.5/3.8 don't run on OpenVINO):**

| Device | prompt t/s | generation t/s |
|---|---|---|
| GPU (OpenVINO) | 50 (6-token prompt) | 12.3 |
| NPU (OpenVINO) | 5 (6-token prompt) | 4.1 |

Takeaways:

- **GPU via SYCL is the clear winner.** The NPU has no working path for Qwen3.5/3.8 yet. For a
  model it can run (Llama-3.2-1B), it was ~3× slower at generation and ~10× slower at prompt
  processing than the same OpenVINO backend on the GPU.
- Qwen3.8-27B generates at **~2.8 tokens/s**, usable for non-interactive or patient use. Its
  prompt processing (~80 t/s) makes long prompts slow too: an 8K-token prompt takes ~100 s.
- Qwen3.5-2B is comfortably interactive at ~33 tokens/s.
- Token generation is memory-bandwidth bound: both models achieve ~37 GB/s effective
  (13.4 GiB × 2.78 ≈ 1.12 GiB × 33). That is well below LPDDR5x's theoretical peak, so newer
  drivers or llama.cpp versions may improve it. Re-run `.\intel\run.ps1 -Mode bench` after updates.

## 9. Fine-tuning later (optional)

Poros cannot run on this machine (Windows, Intel GPU). To fine-tune:

1. On a Linux + NVIDIA (Ampere+) machine or Apple-silicon Mac: `pip install poros-train`,
   `poros train Qwen/Qwen3.8-27B --data chats.jsonl`, then `poros export last --format merged`.
2. Convert the merged Hugging Face model to GGUF here:
   `python llama.cpp\convert_hf_to_gguf.py <merged_dir> --outtype bf16 --outfile C:\models\my-27b-bf16.gguf`
   (`pip install -r llama.cpp\requirements.txt` first).
3. Quantize to fit the GPU:
   `.\build\ReleaseSYCL\bin\llama-quantize.exe C:\models\my-27b-bf16.gguf C:\models\my-27b-IQ4_XS.gguf IQ4_XS`
   (an importance matrix from `llama-imatrix` improves IQ quants).
4. Run it: `.\intel\run.ps1 -Model C:\models\my-27b-IQ4_XS.gguf`.

Alternatively, keep the base GGUF and convert only the LoRA adapter with `llama.cpp\convert_lora_to_gguf.py`,
then load it with `--lora`.

## 10. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| First SYCL run sits for many minutes at high CPU before generating | JIT build. Rebuild with `-SyclArch arl-h` (default) |
| `Visual Studio was not found in a standard install location` from oneAPI | setvars doesn't detect Build Tools; `common.ps1` sets `VS2022INSTALLDIR` for it |
| `'vars.bat' is not recognized` from oneAPI setvars | `NoDefaultCurrentDirectoryInExePath` is set in your shell (some sandboxes/agents set it); `common.ps1` clears it for setvars |
| `Cannot open include file: 'CL/cl2.hpp'` building OpenVINO | wrong OpenCL picked up; install `opencl` via vcpkg, build in a fresh shell |
| `'start_time': is not a member of 'ov::ProfilingInfo'` | OpenVINO too old; install the version in `.devops/openvino.Dockerfile` |
| OpenVINO `Axis 3 out of the tensor rank range` (GPU) / `ZE_RESULT_ERROR_DEVICE_LOST` (NPU) with Qwen3.5/3.8 | backend doesn't support the Gated-DeltaNet hybrid architecture yet; use SYCL |
| `GGML_OPENVINO_STATEFUL_EXECUTION is deprecated` | harmless; don't set it (the in-tree OpenVINO doc is out of date) |
| Out-of-memory loading 27B | lower `-Ctx`, close GPU-heavy apps, use `UD-Q3_K_XL`, or raise the Shared GPU Memory Override |
| PowerShell treats cmake/curl progress as errors | Windows PowerShell 5.1 behaviour; the scripts use `Invoke-Native`, which checks exit codes |

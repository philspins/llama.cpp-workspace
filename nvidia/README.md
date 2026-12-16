# llama.cpp on an NVIDIA GPU (Windows, CUDA)

Scripts for a desktop with an RTX 3080 Ti (12 GB VRAM). They use the **prebuilt** llama.cpp
CUDA release, so no compiler or CUDA Toolkit is needed. This folder does not depend on the rest of
the repo: you can copy just `nvidia\` to another machine. For the Intel laptop setup, see
[../intel/SETUP-INTEL.md](../intel/SETUP-INTEL.md).

## Setup

1. Install the latest NVIDIA Game Ready or Studio driver. Check that it works with `nvidia-smi`.
2. If PowerShell blocks scripts: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.
3. Run these from the folder that contains `nvidia\`:

```powershell
.\nvidia\install-llama.ps1             # latest release, CUDA 12.4 build, into nvidia\bin
.\nvidia\download-models.ps1           # Qwen4-35B-A3B-Unbound, 26.2 GiB, resumable
.\nvidia\launch-qwen.ps1               # OpenAI-compatible server + web UI on http://127.0.0.1:8080
```

To update llama.cpp, run `install-llama.ps1` again. `nvidia\bin\VERSION.txt` shows the installed tag.

## Files

| File | Purpose |
|---|---|
| `common.ps1` | shared helpers: models folder, finds `llama-server.exe`, prints GPU info |
| `install-llama.ps1` | downloads the Windows CUDA release + CUDA runtime DLLs from GitHub into `bin\` |
| `download-models.ps1` | downloads GGUFs to `C:\models` (`$env:LLAMA_MODELS_DIR` overrides). Tags: `moe`, `small`, `dense` |
| `launch-qwen.ps1` | serves Qwen4-35B-A3B-Unbound with the MoE experts split between VRAM and RAM |

## Tuning `launch-qwen.ps1` for 12 GB

The model is 26 GiB, but it is a mixture-of-experts model with only ~3B active weights per token.
The script keeps the 10.7 GiB per-layer embedding table on the CPU (read from disk on demand) and
splits the expert weights: the first `-CpuMoeLayers` layers stay in system RAM, the rest go to VRAM.

The default `-CpuMoeLayers 20` is an estimate and has not been measured. Tune it once:

1. Start the server and send it a long prompt.
2. Watch `nvidia-smi` in another window.
3. If more than ~1 GiB of VRAM is free, lower `-CpuMoeLayers` by 2-3 and repeat. If the server
   fails to load with an out-of-memory error, raise it.

A larger `-Ctx` uses more VRAM, so you may need a higher `-CpuMoeLayers` with it.

## Notes

- **Do not use `--fit` here.** llama.cpp's automatic fitting refuses to run when `-ot` is set,
  and the embedding override needs `-ot`. For models without such an override, `--fit on` (the
  default when `-ngl` is not given) chooses the GPU/CPU split for you.
- **Build from source** only if you want to patch llama.cpp: install the CUDA Toolkit and VS 2022
  Build Tools, then `cmake -B build\ReleaseCUDA -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=86` and
  `cmake --build build\ReleaseCUDA --config Release`. If the bin folder is not
  `build\ReleaseCUDA\bin`, set `$env:LLAMA_CUDA_BIN` to it. `launch-qwen.ps1` finds the binaries.
- The Intel laptop needed a local SYCL patch for this model's BF16 depthwise convolution. CUDA's
  backend already reports BF16 as unsupported for that op and falls back, so stock releases work.

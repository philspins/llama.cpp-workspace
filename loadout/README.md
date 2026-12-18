# Loadout

A local web app for running LLMs on this machine: browse and download models from Hugging Face, manage what is on disk, launch a model with a chosen inference engine, benchmark it and tune its launch parameters.

It is being built in phases. Working today:

- Hardware detection (CPU, memory, GPUs, free disk) and the app shell
- Settings: model folders, engine port, Hugging Face token
- Local library: GGUF files in the model folders and the Hugging Face cache, with split parts grouped, vision projectors and lookup tables linked to their model, and delete
- Discover: search GGUF models on Hugging Face, see each repo's quantizations with size and a first guess at whether it fits this machine
- Downloads: queue with pause, resume and cancel, SHA-256 check against Hugging Face, files stored in `<model folder>\<owner>\<repo>\`
- Engines: finds llama.cpp builds you already have (`nvidia\bin`, `build\Release*\bin`, `LLAMA_CUDA_BIN`, folders added in Settings) and installs releases from GitHub, checked against the published SHA-256
- Run: launch a model with a chosen engine build and parameters, see the command, the live log and the endpoint URL, stop it
- Benchmarks: measure prompt and generation speed either through the engine's server (also gives time to first token and load time) or with `llama-bench`, one at a time and cancelable; every result is kept with its full parameter set and compared on the Benchmarks page
- Estimates: for any launch settings, where the model would sit (GPU and system memory) against what this machine has, and the speed to expect from the benchmark history. The memory figures are computed from the model file, not measured
- Recommended settings per model, saved launch profiles, and a model page with its quantizations, profiles and benchmarks
- Tune: tries the settings that matter for the model on this machine (how much stays on the GPU, micro-batch size, CPU threads, optionally the largest context), benchmarks each and saves the fastest as the "Tuned" profile
- Recommended for this machine: trending Hugging Face models with the quantizations that suit it
- Strata: installed from its GitHub releases (checked against the published SHA-256) with its settings and state kept in `data\engine-state`, not in your user profile. Strata runs only the model builds it knows, so Loadout asks it about each model and says why when it refuses one. Starting and stopping a model with it follows Strata's documented commands but has not been run against a model it accepts
- Magnitude: found when its own installer has put it on the machine (Loadout cannot install it). Loadout starts its server, tells Magnitude to watch the model's folder (this adds that folder to Magnitude's own settings in your profile), sets the context size and loads the model. Magnitude only runs the model families it supports

An engine that cannot run on this machine, or cannot run the chosen model, is shown with the reason and cannot be launched.

## Run it

```powershell
.\loadout\start.ps1
```

This installs the npm packages and builds the web app on first run, then serves everything at `http://127.0.0.1:8642`. Needs Node.js 22.18 or newer.

The server only listens on `127.0.0.1` and refuses requests that do not come from its own page, because it can start programs and delete files.

## Layout

| Folder    | What it holds                                                   |
| --------- | --------------------------------------------------------------- |
| `shared\` | Types used by both sides                                        |
| `server\` | Node backend (Fastify). Runs TypeScript directly, no build step |
| `web\`    | SvelteKit app, built to `web\dist` and served by the backend    |
| `data\`   | Settings, engines and results for this machine (git-ignored)    |

## Develop

```powershell
cd loadout
npm install
npm run dev      # API on :8642, web app with hot reload on :5173
npm run check    # type checks
npm test         # server unit tests
npm run lint     # formatting
```

Environment variables: `LOADOUT_PORT` (default 8642), `LOADOUT_DATA_DIR` (default `loadout\data`), `LLAMA_MODELS_DIR` (first model folder, default `C:\models`).

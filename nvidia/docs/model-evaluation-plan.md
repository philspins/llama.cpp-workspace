# Plan: evaluate the models moved out of C:\models\hub

Written 2026-12-29, updated the same day after a search for better files on Hugging Face. Finished 2026-12-30: see Results.
The sections after Results are the plan as written before the tests.

## Results (2026-12-30)

Raw data: `nvidia\tune-results\model-eval-2026-12-29` (not in git). Scripts: `evals\model-eval`. All at 128K context.

| Model | Coding (19 tasks x 2) | Tool calls (19 x 2) | AIME | MMLU-Pro | Facts found at 16K / 64K / 118K | Speed |
|---|---|---|---|---|---|---|
| Muse | 37/38 | 36/38 | 10/10 | 47/56 | 10 / 10 / 10 of 10 | 68.5 t/s |
| Inkling Ortho RCO | 25/38 | 30/38 | 10/10 | 48/56 | 10 / 10 / 10 | 76 t/s |
| Inkling Ortho AP | 24/38 | 26/38 | 9/10 | 47/56 | 10 / 10 / 10 | 80 t/s |
| Qwen4 | 22/38 | 38/38 | 7/10 | 45/56 | 10 / 10 / 10 | 125 t/s |
| Flint | 16/38 (21 hit the 16,384 token limit) | 25/38 | 10/10 | 42/56 | 5 / 3 / 0 (other sampling, see below) | 70 t/s |
| Defiant, Q8 output layer | 9/38 | 35/38 | - | - | - | 93 t/s, no drafting |
| Inkling AD (first file) | 0/38 (all hit the limit) | 23/38 | - | - | - | 87 t/s, no drafting |

- One tool task contradicted its own instructions and is left out for every model.
- Tuned Inkling: ngram, ubatch 512, q8_0; 5 expert layers on the CPU for RCO, 3 for AP. At 90% full: 56 and 58 t/s.
- DSpark writes at most about 82 (RCO) and 88 t/s (AP) but reads prompts slower, so it loses on total time.
  Probabilistic sampling halves it: AP 43.6 against 84.6 t/s, measured one after the other.
- Flint's recall was measured at temperature 1.0 with 8,192 tokens, the others at 0 with 4,096. Flint at 0 with 16,384
  tokens: 3/10 at 16K, 2/10 at 64K. It says that functions which are in the file do not exist, or lists names until it
  runs out of tokens. Not known: whether the merge, the quantization or the model itself causes this.
- Flint's server crashed once at 118K with "CUDA error: out of memory" (2026-12-30 20:00). Not explained.
- Small CPU model, 20 background requests: Qwen3.5-2B Q4_0 18/20, Qwen3.8-2B Q4_0 14/20, both about 0.4 s. Keep Qwen3.5.

Decision by the rules of stage 4: Qwen4 stays the default and Muse is the choice for hard coding. Inkling RCO beats Flint
and took its place in the router on 2026-12-31. The files of the models that lost were deleted; `scripts\models.ps1` and
`scripts\make-models.ps1` can get or make each of them again. Defiant, Inkling AD and Qwen3.8-2B are not worth adding.

## Dory, Cascade 3 and NemoChonk (2026-12-31 and 2027-01-01)

Raw data: `nvidia\tune-results\model-eval` (not in git). Same questions, scoring and 128K context as above, refusal-free versions of all three.

| Model | Coding | Tool calls | AIME | MMLU-Pro | Facts found at 16K / 64K / 118K | Speed |
|---|---|---|---|---|---|---|
| Dory 2.0 4B Q8_0, 2 loops | 23/38 (9 hit the limit) | 37/38 | 8/10 | 41/56 | 10 / 5 / 6 | 77 t/s |
| Dory 2.0 4B Q8_0, 4 loops | 22/38 (11 hit the limit) | 35/38 | 8/10 | 47/56 | 10 / 7 / 7 | 49 t/s |
| Cascade 3 30B-A3B Q4_K_M | 20/38 (7 hit the limit) | 32/38 | 9/10 | 42/56 | 8 / 3 / 2 | 70 t/s, not tuned |

- Dory at 1 and 3 loops: 111 and 60 t/s. Cascade 3 reads later prompts at 1,000 t/s with ubatch 2048 and 470 with 512.
- Quality ran on several server slots at once (`quality-parallel.ps1`), the older models on one. Speed was measured on one slot.
- Not known: whether the weak recall of both hybrid models comes from the models, the edited weights, the q8_0 KV cache or llama.cpp.
- Dory needs an unreleased llama.cpp build (`nvidia\build-dory.ps1`).
- NemoChonk 95B-A7B IQ2_S (34.3 GB) loads at 32K context and wrote about 18 t/s, but the check stopped it after 22 s with 692 MiB of RAM free (23 GB were free before the start). No quality tests. Script: `memory-nemochonk.ps1`.

None of them is worth adding to the router: Qwen4 is faster and better at tools and recall, and Muse is better at coding.
The files were deleted on 2027-01-01; `scripts\download-models.ps1` can get each of them again.

## What we have

Tuned models (RTX 3080 Ti 12 GB, 128K context or more):

| Model | Writing speed | Quality tested here? |
|---|---|---|
| Qwen4 35B-A3B IQ3_S | 113-131 t/s | Long-context recall 10/10 at 16K and 145K. IFEval once, with old sampling settings |
| Flint v1.1 merged Q4 | 71 t/s | Only that the merge kept the model's answers |
| Muse 30B IQ2_XXS | 68 t/s | No |
| Loyal 6GB | 47 t/s (one run, 96K context) | No |

`nvidia\tune-results\report.md` has an empty reasoning table: that part of `tune-models.ps1` never produced results. So
the new models need the same quality test run on the current ones, or there is nothing to compare them with.

Not evaluated yet:

| File in C:\models | What it is | Role it could fill |
|---|---|---|
| Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf (7.44 GiB) | 26B MoE, 3.4B active, images, uncensored | Main model, against Flint and Muse |
| Qwen3.5-9B-The-Defiant-Fable-...-MTP-Q6_K.gguf (8.16 GiB) | 9B fine-tune, images, uncensored, own MTP drafter | Main model, against Flint and Muse |
| Qwen3.8-2B-Q8_0.gguf (1.93 GiB) | 2B reasoning distill | `small` on the CPU, against Qwen3.5-2B Q4_0 |

Helper files: `mmproj-Inkling-2-Mini-Uncensored-F16.gguf`, `mmproj-Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-F16.gguf`
(images) and `Inkling-2-Mini-DFlash2-BF16.gguf` (drafter, see below).

## Better files (Hugging Face search, 2026-12-29)

All downloaded or made on 2026-12-29.

| Model | Test this | Instead of | Why |
|---|---|---|---|
| Inkling, first choice | `Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf` (10.07 GB) | AD-IQ2_XXS-Q2 (7.98 GB) | Same RCO method as our Qwen4 file. The original RCO file keeps 98.0% of the full model's benchmark average |
| Inkling, smaller | `Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf` (8.61 GB) | same | Its base file was tuned on tool-use data and passed 42 of 44 coding-agent runs |
| Inkling drafter | `dspark-Inkling-2-Mini-Q8_0.gguf` (404 MB) | DFlash2 BF16, unusable here | Same repo, and our build has `draft-dspark` |
| Defiant | Our Q6_K with only the output layer changed to Q8_0 or Q6_K | the file as it is | That layer is 16-bit: 1,940 MiB. Q8_0 frees about 900 MiB, Q6_K 1,144 MiB. No download |
| Qwen3.8-2B | `Qwen3.8-2B-Distill-heretic.i1-Q4_0.gguf` (1.20 GB, mradermacher) | Q8_0 (2.08 GB) | Same type and size as the current `small`, so a fair test. It is an uncensored version |

The three Inkling files are in `Abiray/Inkling-2-Mini-Uncensored-Ortho-GGUF`. Notes:

- "Ortho" combines an uncensoring edit with one against endless reasoning. Its author reports no loops and no refusals
  in 12 tasks per file. That is one person's small test, and the 98.0% was measured before these edits.
- Skip RCO IQ2_S (9.28 GB): 94.3% on the same benchmarks, and the Ortho author left it out because it looped.
- RCO IQ3_S (11.64 GB, 99.2%) is the step up if Q2_K_XL is fast enough but not good enough.
- The quality figures come from different tests, so they do not rank AP, RCO and our current file against each other.
  Stage 2 has to.
- Defiant: mradermacher's i1-Q6_K is smaller by exactly the output layer, but lacks the TOOLS chat template. Smaller
  types (Q5, Q4) are not needed for VRAM and cost quality.
- There is a Q4_0 of Qwen3.8-2B by leventkoldas that llama.cpp cannot load.

### VRAM at 128K

Calculated with `llama-fit-params` on the files we have; the model was not loaded. MiB:

| | Weights | KV q8_0 | KV q4_0 | Compute, batch 128 / 256 / 512 |
|---|---|---|---|---|
| Inkling, current file | 7,354 | 2,289 | 1,215 | 645 / 779 / 1,047 |
| Defiant, current file | 7,356 | 2,228 | not calculated | - / - / 704 (2,580 at 2048) |

Peaks for Inkling with q8_0 KV, batch 256, about 500 for the DSpark drafter and 600 for the desktop and CUDA (both
assumed). The limit is 11,776:

| File | All on the GPU | Expert layers to move to the CPU |
|---|---|---|
| Current AD-IQ2_XXS-Q2 | 11,500 | 0 |
| Ortho AP-IQ2_XXS | 12,100 | about 2 |
| Ortho RCO Q2_K_XL | 12,900 | about 4 |
| Ortho RCO IQ3_S | 14,400 | about 7 |

`--n-cpu-moe` moves the first layers first. Layers 0-5 run once per token, layers 6-17 three times, so up to 6 is
cheap and more costs speed. A q4_0 KV cache would replace about 3 of these layers. llama.cpp accepts it in the
calculation, but the Ortho author says Inkling does not support it, so check recall before relying on it.

## Can they match the tuned models?

| | Inkling 2 Mini | Defiant 9B | Qwen3.8-2B |
|---|---|---|---|
| Fits fully on the GPU | The current file; the better ones with 2-4 expert layers on the CPU | Yes | Not needed, runs on the CPU |
| VRAM at 128K | See the tables above | About 10.6 GiB now, 9.7 with a Q8_0 output layer (batch 512, without MTP buffers) | none |
| Speed without drafting (estimate) | 50-75 t/s, a little less with layers on the CPU | 65-85 t/s | About as fast as now with the Q4_0 file |
| Speed with drafting (estimate) | 70-110 t/s | 90-110 t/s | MTP may win some of it back |
| Similar level likely? | Yes | Yes | Only if its answers are clearly better |
| Main risk | Quality: this file is squeezed hard | Quality: only 9B | Whether its answers are better at all |

Where the estimates come from:

- Inkling: the publisher measured 44 t/s on an A10 with a 15 GB file. This card has about 1.5x the memory bandwidth and
  the file is half the size. The middle 12 layers run three times per token, which is why it is slower than its size suggests.
- Defiant: about 7.2 GiB is read per token, 6.3 with a Q8_0 output layer, which should make it about 10% faster. The publisher reports
  130 to 185 t/s from MTP on an RTX 5090.
- Inkling's quality: the publisher's comparison of the same file type (original, not uncensored) picks the full model's
  next token 84.3% of the time, against 88.5% for the 10.4 GB file and 96.3% for the 16.5 GB one.
- Defiant's published scores compare multiple-choice tests with thinking off. They say little about coding or tool use.

## Before testing

1. Check the sha256 of all six files against the values below. This PC has corrupted files before.
2. Download the Inkling files and the 2B Q4_0 (about 20 GB) and check their sha256: Inkling
   below, the 2B file on its Hugging Face page. The DFlash2 drafter we
   have was made for another program (Magnitude) and lacks what llama.cpp needs. If DSpark disappoints, the llama.cpp
   version is `na0x2c6/Inkling-2-Mini-DFlash2-GGUF`, Q8_0 (538 MB) or Q4_K_M (300 MB).
   Make the Defiant file with `llama-quantize --allow-requantize --output-tensor-type q8_0 <in> <out> Q6_K`, then check
   that no other tensor changed.
3. Stop the router cleanly (Ctrl+C in its window), so conversations are written to disk first.

| File | sha256 |
|---|---|
| Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf | 3602e1e4e5226f3c3ca2b5bcf708a6bb06a63721389029c3f902ddf1a42762a2 |
| mmproj-Inkling-2-Mini-Uncensored-F16.gguf | 5a72e0b6e2bef13c3f455f4edb85df0c752b92ff76ab46af879eae088163efe6 |
| Inkling-2-Mini-DFlash2-BF16.gguf | 605d384c6c1f2ef1589d6a4f607df4a0a7d066767b4e6ee20f2a26b032d057a6 |
| Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K.gguf | 2e8be304734e365f6b77f95f255f7cbc3aa46dd112d4169f1ea5a42266e6ef76 |
| mmproj-Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-F16.gguf | f70dc3509053962b0d0d3ee8a7eacebf5d60aa560cad78254ae8698516ae029f |
| Inkling-2-Mini-Uncensored-Ortho-GSQ-RCO-Q2_K_XL.gguf | eb90ab32aadb7356f25e6c8b2be0c96806fdf441f2f1ae27fa0e3b9c2a987141 |
| Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf | 2e8a7fb6222d361b703e8c44ace8805ad8f42ea0c1ceee8170c52dd4d2e55e07 |
| dspark-Inkling-2-Mini-Q8_0.gguf (Ortho repo) | 7cca0010feae71c25c8530b202e05fd9d1eae09f635ae4f5f31b9f20470e8c48 |
| Qwen3.8-2B-Q8_0.gguf | 866773b0d68f09a1db9733555e92daff85b617f9a2e601773dff494c5ca2bbf2 |

## Stage 1: quick look (about 10 minutes per model)

Start each model at 32K, then 128K, without drafting. Same test texts as the Flint and Muse tuning, two rounds.

Check: it loads, writes sense, closes its reasoning, makes a valid tool call, reads one image. Note t/s and peak VRAM.

Continue with a main model only if, at 128K, it
- leaves at least 512 MiB of VRAM free with the desktop in use, and
- writes at 45 t/s or more without drafting (Muse managed 44 before drafting).

## Stage 2: quality screen (about 1.5 hours per model, estimate)

Before any fine tuning, because a fast model with worse answers is no use. Run on Inkling and Defiant and, once, on
Qwen4, Flint and Muse as the baseline (Loyal optional). Same questions and token limit for all, each model's own
recommended sampling:

1. `evals\reason-eval.py --aime-limit 10 --math-limit 40 --mmlupro-limit 56`: accuracy, loops, unclosed reasoning.
2. `evals\longctx-eval.py --tokens 16000,64000,120000`: does it still find details deep in a long prompt?
3. 20 coding tasks with tests that run, and 20 tool calls checked for valid format. These scripts still have to be written.
   They matter most, since the server is mainly used for coding.

With this few questions, only large gaps count: about 15 points or more on a suite. For a close result, run the full
suites (roughly 4 hours per model).

Continue if the model beats Flint or Muse on coding and tool calls, or is about equal and faster.

## Stage 3: tuning (about 2-3 hours per model)

One setting at a time, then a final on new texts with the best four, then 128K filled to 90%. This is the method used
for Muse. Each model first needs a launcher (`launch-inkling.ps1`, `launch-defiant.ps1`) with `-PrintArgs`.

Inkling 2 Mini:

| Step | Try | Why |
|---|---|---|
| Expert layers on the CPU | 2-6 for the Ortho files | Makes room; cheap up to 6 (see VRAM above) |
| KV cache | q8_0, q4_0 | q4_0 frees about 1 GiB at 128K, but may not work well: check recall before keeping it |
| Prompt batch | 256, 512, 1024, 2048 | Small ones free VRAM for the drafter |
| Drafter | none; DSpark at 1, 2, 3, 5 tokens; DFlash2 if DSpark disappoints | DSpark gave 1.3x on an A100. DFlash2: 2-2.8x claimed on a server GPU, no gain on new text for a llama.cpp user |
| Sampling | greedy, probabilistic | Probabilistic was in Muse's best setup |
| Copying | with and without ngram-mod 16/32/64 | Helped Muse on code edits |
| Context | 64K, 128K, 192K | Only 4 of 24 layers keep the full context, so 192K may fit with q4_0 |

If it is fast but the answers are too weak, test Ortho RCO IQ3_S. It needs about 7 expert layers on the CPU.

Defiant 9B:

| Step | Try | Why |
|---|---|---|
| KV cache | q8_0, q4_0 | q4_0 frees about 1 GiB at 128K |
| Prompt batch | 512, 1024, 2048 | Prompt speed against VRAM |
| Drafter | none; MTP at 1, 2, 3, 4 tokens | Built into the file, so nothing to download |
| Sampling | greedy, probabilistic | As above |
| Copying | MTP with and without ngram-mod | Low priority: ngram drafting made Qwen4 slower on 2026-12-29 |
| Context | 64K, 128K, 192K | Only 1 in 4 layers keeps the full context |

Leave the "spoon" and "einstein" modes off: they make it think for longer. If VRAM is still too tight with
the smaller output layer, the MTP Q5_K_S file (7.67 GB) is the next step down.

Qwen3.8-2B, on the CPU only:

- Compare with Qwen3.5-2B Q4_0 on 20 typical background requests (titles, short summaries), with thinking off as now.
- Measure time to the full answer, with 8 threads and `-dev none`, with and without MTP.
- Its published gains (MMLU 28% to 55%, GSM8K 33% to 64%) are with step-by-step reasoning, which `small` does not use.
- Swap it in only if the answers are clearly better and it takes at most 1.3x as long. Test the Q4_0 file, not
  the Q8_0 one.

## Stage 4: decide

| Result | Action |
|---|---|
| Better than Flint or Muse in quality, 65 t/s or more | Add to `serve-models.ps1`, consider retiring the weaker model |
| About equal, but clearly faster or longer context | Add as an extra choice |
| Worse quality, whatever the speed | Do not add; ask before deleting the files |

Qwen4 stays the default unless a new model beats it on coding and tool calls: neither is likely to be faster.

## Order and time

1. Checksums and stage 1 for all three: about 45 minutes.
2. Quality baseline for Qwen4, Flint and Muse: about 4.5 hours, one night.
3. Quality screen for Inkling and Defiant: about 3 hours.
4. Tuning for those that pass: 2-3 hours each.

The router has to be off for all of it except the Qwen3.8-2B test.

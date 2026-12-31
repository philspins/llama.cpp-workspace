<#
.SYNOPSIS
  Build the model files that nobody publishes, from downloads. Each result is compared with the checksum of ours.

  qwen4-mtpv6   Qwen4 with Gerombo's newer MTP head (v6) in place of its own: what the router serves.
  flint-merged  Flint UD-Q4_K_XL with the refusal-removal adapter baked in: 72 t/s against 30 with the adapter loaded.
  defiant-outq8 Defiant 9B Q6_K with a Q8_0 output layer instead of BF16: 0.95 GB less VRAM.

  Two more files we tested, without a target here:
  - Flint Q3 merged: scripts\merge-lora.py with base flint-v1.1-UD-Q3_K_XL.gguf, 6 rounds and the Q4 file as source.
    SHA-256 83e11c1ab18f5a51282d77986ec9f0491c289025713063c6635ba66345f5b95a
  - MTPv6 as a separate drafter: llama-quantize --allow-requantize v6-full.gguf (below) to Q8_0.
    SHA-256 664cf8ca545176f49e41efdf7f4360f8cee0b2ea82196205aedb59c7d61fe4ea

  Python needs numpy, and for qwen4-mtpv6 also torch, transformers, safetensors and sentencepiece.

.EXAMPLE
  .\scripts\download-models.ps1 -Only moe,qwen4-mtp,qwen4-mtpv6-src
  .\scripts\make-models.ps1 qwen4-mtpv6

  .\scripts\download-models.ps1 -Only flint,flint-lora,flint-imatrix
  .\scripts\make-models.ps1 flint-merged

  .\scripts\download-models.ps1 -Only defiant
  .\scripts\make-models.ps1 defiant-outq8
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('qwen4-mtpv6', 'flint-merged', 'defiant-outq8')][string]$Name,
    [string]$Python = 'python',
    # Where the result goes. Default: the model's folder.
    [string]$OutDir = ''
)
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'nvidia\common.ps1')
$root = Split-Path -Parent $PSScriptRoot
$quantize = Find-LlamaExe 'llama-quantize'
if (-not (Test-Path -LiteralPath (Join-Path $root 'llama.cpp\convert_hf_to_gguf.py'))) { throw 'llama.cpp is empty - run git submodule update --init' }

function Get-Source([string]$File, [string]$Tag) {
    $p = Get-ModelPath $File
    if (-not (Test-Path -LiteralPath $p)) { throw "Missing $File - run .\scripts\download-models.ps1 -Only $Tag" }
    $p
}
function Get-Target([string]$Folder, [string]$File) {
    $d = if ($OutDir) { $OutDir } else { Join-Path $ModelsDir $Folder }
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    $p = Join-Path $d $File
    if (Test-Path -LiteralPath $p) { throw "$p exists already." }
    $p
}
# A different result can still work: another llama.cpp release may round differently.
function Test-Result([string]$Path, [string]$Sha256) {
    $h = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($h -eq $Sha256) { Write-Host "OK, same as ours: $Path" } else { Write-Warning "$Path differs from ours.`n  ours $Sha256`n  this $h" }
}

switch ($Name) {
    'qwen4-mtpv6' {
        $part1 = Get-Source 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf' 'moe'
        $part2 = Get-Source 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf' 'moe'
        $mtp = Get-Source 'mtp-Qwen4-35B-A3B-Unbound-Q8_0.gguf' 'qwen4-mtp'
        $src = Split-Path -Parent (Get-Source 'model-mtp-bf16.safetensors' 'qwen4-mtpv6-src')
        $out = Get-Target 'Qwen4-35B-A3B-Unbound' 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf'
        $out2 = $out -replace '-00001-of-', '-00002-of-'
        $tmp = Join-Path (Split-Path -Parent $out) 'build-mtpv6'
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        foreach ($f in 'config.json', 'generation_config.json', 'tokenizer_config.json', 'tokenizer.json', 'model-mtp-bf16.safetensors') { Copy-Item -LiteralPath (Join-Path $src $f) -Destination $tmp }
        # The index lists the whole model; keep the MTP file only.
        Invoke-Native $Python @('-I', '-c', "import json,sys; d=json.load(open(sys.argv[1])); d['weight_map']={k:v for k,v in d['weight_map'].items() if v=='model-mtp-bf16.safetensors'}; json.dump(d,open(sys.argv[2],'w'),indent=1)",
                                (Join-Path $src 'model.safetensors.index.json'), (Join-Path $tmp 'model.safetensors.index.json'))
        Invoke-Native $Python @((Join-Path $root 'llama.cpp\convert_hf_to_gguf.py'), $tmp, '--mtp', '--outtype', 'bf16', '--outfile', "$tmp\v6-bf16.gguf") | Select-Object -Last 2
        # The published drafter supplies the metadata and the shared tensors, v6 the rest.
        Invoke-Native $Python @('-I', "$PSScriptRoot\gguf-splice.py", $mtp, "$tmp\v6-bf16.gguf", "$tmp\v6-full.gguf")
        Invoke-Native $quantize @('--allow-requantize', '--pure', "$tmp\v6-full.gguf", "$tmp\v6-q4k.gguf", 'Q4_K') | Select-Object -Last 2
        Invoke-Native $Python @('-I', "$PSScriptRoot\gguf-splice.py", $part1, "$tmp\v6-q4k.gguf", $out, 'blk.40.')
        if (-not (Test-Path -LiteralPath $out2)) { New-Item -ItemType HardLink -Path $out2 -Target $part2 | Out-Null }
        Test-Result $out '280f4a365422511708d6f7ad5cfa8275a5cabea32901d2d3d9c43aac05777967'
        Remove-Item -LiteralPath $tmp -Recurse
    }
    'flint-merged' {
        $base = Get-Source 'flint-v1.1-UD-Q4_K_XL.gguf' 'flint'
        $lora = Get-Source 'Flint-v1.1-Uncensored-experimental-thinking-LoRA.gguf' 'flint-lora'
        $imatrix = Get-Source 'imatrix_unsloth.gguf_file' 'flint-imatrix'
        $out = Get-Target 'Flint-v1.1-Uncensored' 'flint-v1.1-Uncensored-UD-Q4_K_XL.gguf'
        $dll = Join-Path (Split-Path -Parent $quantize) 'ggml-base.dll'
        # verify computes everything again and compares it with the file.
        foreach ($mode in 'merge', 'verify') {
            Invoke-Native $Python @('-I', "$PSScriptRoot\merge-lora.py", (Join-Path $root 'llama.cpp\gguf-py'), $dll, $base, $lora, $imatrix, $out, $mode, '3', $base)
        }
        Test-Result $out '8097ee73e763ba6abe9638e303cdedf9ec31c070f1c7756665c65a02255ab568'
    }
    'defiant-outq8' {
        $in = Get-Source 'Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K.gguf' 'defiant'
        $out = Get-Target 'Qwen3.5-9B-Defiant-Fable-Uncensored' 'Qwen3.5-9B-The-Defiant-Fable-Uncnr-Heretic-plusIQ-TOOLS-NEO-MAX-MTP-Q6_K-outQ8.gguf'
        Invoke-Native $quantize @('--allow-requantize', '--output-tensor-type', 'q8_0', $in, $out, 'Q6_K', '8') | Select-Object -Last 2
        Test-Result $out 'ae673d78cf811b1722b691e0fd26cd26e0676abb45a926af32f2a1e0c350f47b'
    }
}

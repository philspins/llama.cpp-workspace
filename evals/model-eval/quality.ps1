# Quality tests. For each name: start the server with its settings, run the wanted parts, stop it. Finished questions are skipped on a rerun.
param([string[]]$Names, [string[]]$Parts = @('smoke', 'codetool'), [int]$Seeds = 2, [int]$Port = 8090, [string]$LongTokens = '16000,64000,118000')
$Names = @($Names -split ','); $Parts = @($Parts -split ',')
. "$PSScriptRoot\harness.ps1" -Tag 'quality' -Port $Port
$py = if ($env:EVAL_PYTHON) { $env:EVAL_PYTHON } else { "$ws\evals\work\lmeval-venv\Scripts\python.exe" }; $env:PYTHONIOENCODING = 'utf-8'; $env:PYTHONUNBUFFERED = '1'
$ErrorActionPreference = 'Continue'
function Saved([string]$F) { $c = @{}; (Get-Content "$res\$F-best.json" -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $c[$_.Name] = $_.Value }; foreach ($k in 'PromptCache', 'CacheDiskMiB', 'CacheRamMiB') { $c.Remove($k) }; $c }
$set = @{
    qwen4       = @('launch-qwen.ps1', (Saved 'qwen'), $false)
    flint       = @('launch-flint.ps1', (Saved 'flint'), $true)
    muse        = @('launch-muse.ps1', (Saved 'muse'), $true)
    'ink-rco'   = @('launch-inkling.ps1', @{ CpuMoeLayers = 6; Spec = 'dspark'; SpecDraftMax = 2; UBatch = 256 }, $true)
    'ink-ap'    = @('launch-inkling.ps1', @{ CpuMoeLayers = 4; Spec = 'dspark'; SpecDraftMax = 2; UBatch = 256; ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-Ortho-AP-IQ2_XXS.gguf') }, $true)
    'ink-old-nodraft' = @('launch-inkling.ps1', @{ CpuMoeLayers = 0; Spec = 'none'; UBatch = 256; ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf') }, $true)
    'ink-old'   = @('launch-inkling.ps1', @{ CpuMoeLayers = 2; Spec = 'dspark'; SpecDraftMax = 2; UBatch = 256; ModelPath = (Get-ModelPath 'Inkling-2-Mini-Uncensored-AD-IQ2_XXS-Q2.gguf') }, $true)
    defiant     = @('launch-defiant.ps1', @{ Spec = 'mtp'; SpecDraftMax = 2; UBatch = 512 }, $false)
    # Needs $env:LLAMA_CUDA_BIN = build\dory\bin.
    'dory-k2'   = @('launch-dory.ps1', @{ Loops = 2 }, $true)
    'dory-k4'   = @('launch-dory.ps1', @{ Loops = 4 }, $true)
    cascade3    = @('launch-nemotron.ps1', @{ Model = 'cascade3' }, $true)
    nemochonk   = @('launch-nemotron.ps1', @{ Model = 'nemochonk' }, $true)
}
foreach ($n in $Names) {
    $l, $cfg, $think = $set[$n]; $log = "$dir\logs\q-$n"; $o = "$dir\quality\$n"; New-Item -ItemType Directory -Force $o | Out-Null
    $a = @(& "$nv\$l" @cfg -Port $Port -ListenHost '127.0.0.1' -PrintArgs) | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }
    Set-Content "$log.args.txt" ($a -join ' ')
    $p = Start-Process $exe -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log"; $null = $p.Handle
    $end = (Get-Date).AddSeconds(300); $ok = $false
    while (-not $ok -and -not $p.HasExited -and (Get-Date) -lt $end) { Start-Sleep 1; try { $ok = (Invoke-WebRequest "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { } }
    if (-not $ok) { Say "$n : load failed"; Stop-Server $p; continue }
    foreach ($part in $Parts) {
        $t0 = Get-Date
        switch ($part) {
            'smoke'    { & $py -I "$PSScriptRoot\smoke.py" $base 2>&1 | Tee-Object "$o\smoke.txt" }
            'probe'    { & $py -I "$PSScriptRoot\probe.py" $base cron $(if ($n -eq 'flint') { 32768 } else { 6000 }) "$ws\evals\code-tool-eval.py" 2>&1 | Out-File "$o\probe.log" -Encoding utf8 }
            'tools'    { & $py "$ws\evals\code-tool-eval.py" --url $base --out $o --suites tools --seeds $Seeds 2>&1 | Out-File "$o\tools.log" -Append -Encoding utf8 }
            'codetool' { & $py "$ws\evals\code-tool-eval.py" --url $base --out $o --seeds $Seeds 2>&1 | Out-File "$o\codetool.log" -Append -Encoding utf8 }
            'reason'   { & $py "$ws\evals\reason-eval.py" --url $base --out $o --suites aime26,mmlupro --aime-limit 10 --mmlupro-limit 56 --max-tokens 16384 2>&1 | Out-File "$o\reason.log" -Append -Encoding utf8 }
            'recall'   { & $py -I "$PSScriptRoot\recall.py" $base "$ws\evals\longctx-eval.py" "$o\recall.jsonl" $LongTokens 2>&1 | Out-File "$o\recall.log" -Append -Encoding utf8 }
            'longctx'  { $x = @('--url', $base, '--tokens', $LongTokens, '--out', "$o\longctx.json"); if ($think) { $x += '--think' }; if ($n -eq 'flint') { $x += '--max-tokens', '16384' }; & $py "$ws\evals\longctx-eval.py" @x 2>&1 | Out-File "$o\longctx.log" -Append -Encoding utf8 }
        }
        Say ("$n $part : {0:N1} min, VRAM $(Get-Vram), last: {1}" -f ((Get-Date) - $t0).TotalMinutes, $(if ($part -ne 'smoke') { Get-Content "$o\$part.log" -Tail 1 -Encoding utf8 }))
        if ($p.HasExited) { Say "$n : server stopped"; break }
    }
    Stop-Server $p
}
Say 'quality done'

<#
.SYNOPSIS
  Benchmark the Qwen4-35B-A3B CUDA setup to tune .\nvidia\launch-qwen.ps1.

.DESCRIPTION
  -Mode sweep (default). Stop llama-server first: this needs the GPU to itself.
    Runs llama-bench once per configuration (a configuration that runs out of VRAM fails alone),
    changing one setting per stage, in this order:
      ncmoe    -CpuMoeLayers values   (experts kept in system RAM; the biggest speed/VRAM trade-off)
      ubatch   -UBatch values         (prompt-processing batch; bigger = faster prompts, more VRAM)
      threads  -Threads values        (CPU threads for the CPU-side experts)
      kv       -CacheType values      (KV cache type; f16 doubles its VRAM)
    For each configuration it records prompt (pp) and generation (tg) tokens/s at every -Depth, and
    the peak VRAM in use, plus that peak projected to a server running at -ServerCtx. Each configuration is scored by the time of a typical Claude Code step:
    reading -StepPrompt new tokens plus writing -StepGen tokens, averaged over the depths. The
    fastest one whose projected VRAM leaves -HeadroomMiB free becomes the base for the next stage. At the end it prints the launcher arguments
    for the winner.
    llama-bench has no --ple, so it reads the IQ4_NL engram table in part 2 even if you serve with
    -Engram q8. That table is read from disk on the CPU either way, so the speeds still apply.

  -Mode server. Measures the server you are running, with your real launcher settings:
    1. a cold chat request with a -ServerPrompt token user message (prompt reading speed),
    2. a follow-up turn adding about -StepPrompt tokens (how much of the cache is reused, and
       generation speed at that depth).
    With -Parallel 1 this replaces the conversation cached in the server, so the next Claude Code
    request re-reads its whole prompt once.

  Results go to nvidia\bench-results\ as CSV.

  VRAM: on Windows the NVIDIA driver can quietly spill CUDA memory into system RAM when VRAM runs
  out (Sysmem Fallback). A configuration then "fits" but runs far slower. To get errors instead,
  in NVIDIA Control Panel > Manage 3D settings > Program Settings, add nvidia\bin\llama-bench.exe
  and llama-server.exe and set "CUDA - Sysmem Fallback Policy" to "Prefer No Sysmem Fallback".

.EXAMPLE
  .\nvidia\bench.ps1                                    # all four stages
  .\nvidia\bench.ps1 -Stages ncmoe -CpuMoeLayers 20,22,24,26
  .\nvidia\bench.ps1 -Depth 0,32768,65536 -Reps 3       # slower, closer to long sessions
  .\nvidia\bench.ps1 -DryRun                            # print the llama-bench commands only
  .\nvidia\bench.ps1 -Stages ncmoe -BaseUBatch 2048 -BaseThreads 24   # re-check -CpuMoeLayers at the best batch size
  .\nvidia\bench.ps1 -Mode server -Label 'ncmoe22 ctx128k'
#>
param(
    [ValidateSet('sweep', 'server')][string]$Mode = 'sweep',

    # --- sweep ---
    [ValidateSet('ncmoe', 'ubatch', 'threads', 'kv')][string[]]$Stages = @('ncmoe', 'ubatch', 'threads', 'kv'),
    [int[]]$CpuMoeLayers = @(18, 20, 22, 24, 26),
    [int[]]$UBatch = @(512, 1024, 2048),
    [int[]]$Threads = @(8, 16, 24),
    [ValidateSet('q8_0', 'f16')][string[]]$CacheType = @('q8_0', 'f16'),
    # Starting values for the settings a stage does not sweep. Threads 0 = llama.cpp default.
    [int]$BaseCpuMoeLayers = 22,
    [int]$BaseUBatch = 512,
    [int]$BaseThreads = 0,
    [ValidateSet('q8_0', 'f16')][string]$BaseCacheType = 'q8_0',
    # Context already filled when each test runs. Deeper is slower to run but closer to real sessions.
    [int[]]$Depth = @(0, 32768),
    [int]$Prompt = 2048,     # tokens per prompt-processing test
    [int]$Gen = 128,         # tokens per generation test
    [int]$Reps = 2,          # repetitions per test
    # Context size you serve with (launch-qwen.ps1 -Ctx). llama-bench only allocates what its tests need,
    # so the KV cache for the rest is added to each configuration's measured VRAM; a configuration is only
    # picked if that projection leaves -HeadroomMiB free for the desktop and other apps.
    [int]$ServerCtx = 131072,
    [int]$HeadroomMiB = 512,
    [switch]$DryRun,

    # --- scoring (sweep) and follow-up size (server): a typical Claude Code step ---
    [int]$StepPrompt = 2000,
    [int]$StepGen = 300,

    # --- server ---
    [string]$Server = 'http://127.0.0.1:8080',
    [int]$ServerPrompt = 20000,
    [string]$Label = '',

    [string]$OutDir = (Join-Path $PSScriptRoot 'bench-results')
)

. "$PSScriptRoot\common.ps1"

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# Average CPU use over a few seconds. Generation leans on the CPU (experts kept in system RAM), so a
# busy CPU (a download being hashed, a virus scan, a build) makes a configuration look slower than it is.
function Get-CpuBusyPct {
    $s = 1..3 | ForEach-Object {
        (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        Start-Sleep -Milliseconds 700
    }
    [int](($s | Measure-Object -Average).Average)
}

function Get-VramUsedMiB {
    $v = & nvidia-smi.exe --query-gpu=memory.used --format=csv,noheader,nounits 2>$null | Select-Object -First 1
    if ($v) { [int]$v } else { 0 }
}
$vramTotal = [int](& nvidia-smi.exe --query-gpu=memory.total --format=csv,noheader,nounits | Select-Object -First 1)

# =====================================================================================
# server mode
# =====================================================================================
if ($Mode -eq 'server') {
    $props = Invoke-RestMethod -Uri "$Server/props" -TimeoutSec 10
    $nCtx = [int]$props.default_generation_settings.n_ctx
    if ($ServerPrompt + $StepPrompt + 2 * $StepGen + 512 -gt $nCtx) {
        throw "-ServerPrompt $ServerPrompt + -StepPrompt $StepPrompt does not fit the server's context ($nCtx)."
    }

    function Invoke-Json([string]$Path, $Body, [int]$TimeoutSec = 3600) {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 20 -Compress))
        Invoke-RestMethod -Uri "$Server$Path" -Method Post -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec $TimeoutSec
    }

    $repo = Join-Path (Split-Path -Parent $PSScriptRoot) 'llama.cpp'
    $repo = Split-Path -Parent $PSScriptRoot
    $pool = (Get-ChildItem -Path (Join-Path $repo 'llama.cpp\tools\server'), (Join-Path $repo 'llama.cpp\common') -Filter *.cpp -File |
             Sort-Object FullName | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    $sample = $pool.Substring(0, [Math]::Min(40000, $pool.Length))
    $charsPerToken = $sample.Length / (Invoke-Json '/tokenize' @{ content = $sample }).tokens.Count
    $need = [int](($ServerPrompt + $StepPrompt) * $charsPerToken * 1.05)
    if ($need -gt $pool.Length) { throw "Not enough source text for -ServerPrompt $ServerPrompt." }
    # A random start, so the first request can't reuse anything already cached.
    $start = Get-Random -Minimum 0 -Maximum ($pool.Length - $need)
    $text1 = $pool.Substring($start, [int]($ServerPrompt * $charsPerToken))
    $text2 = $pool.Substring($start + $text1.Length, [int]($StepPrompt * $charsPerToken))

    $msgs = @(@{ role = 'user'; content = "Summarize what this code does.`n`n$text1" })
    Write-Host "Request 1: cold prompt of ~$ServerPrompt tokens (server context $nCtx)..."
    $vramBefore = Get-VramUsedMiB
    $r1 = Invoke-Json '/v1/chat/completions' @{ messages = $msgs; max_tokens = $StepGen; temperature = 0.7 }
    $msgs += @{ role = 'assistant'; content = [string]$r1.choices[0].message.content }
    $msgs += @{ role = 'user'; content = "Now this part.`n`n$text2" }
    Write-Host "Request 2: follow-up adding ~$StepPrompt tokens..."
    $r2 = Invoke-Json '/v1/chat/completions' @{ messages = $msgs; max_tokens = $StepGen; temperature = 0.7 }
    $vramAfter = Get-VramUsedMiB

    $rows = foreach ($p in @(@{ n = 'cold'; r = $r1 }, @{ n = 'follow-up'; r = $r2 })) {
        $t = $p.r.timings
        [pscustomobject]@{
            time = $stamp; label = $Label; request = $p.n; n_ctx = $nCtx
            cached_tokens = $t.cache_n; prompt_tokens = $t.prompt_n
            prompt_s = [Math]::Round($t.prompt_ms / 1000, 1); prompt_tps = [Math]::Round($t.prompt_per_second, 1)
            gen_tokens = $t.predicted_n; gen_tps = [Math]::Round($t.predicted_per_second, 2)
            vram_used_mib = $vramAfter; vram_total_mib = $vramTotal
        }
    }
    $rows | Format-Table -AutoSize
    if ($rows[1].cached_tokens -lt $rows[0].cached_tokens + $rows[0].prompt_tokens * 0.9) {
        Write-Warning 'The follow-up re-read most of the prompt: the server did not reuse its cache.'
    }
    if ($vramAfter -ge $vramTotal - 300) {
        Write-Warning "VRAM is nearly full ($vramAfter of $vramTotal MiB). Check Sysmem Fallback (see .\nvidia\bench.ps1 -?)."
    }
    $csv = Join-Path $OutDir 'server.csv'
    $rows | Export-Csv -LiteralPath $csv -NoTypeInformation -Append
    Write-Host "Appended to $csv"
    return
}

# =====================================================================================
# sweep mode
# =====================================================================================
$model = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00001-of-00002.gguf'
$part2 = Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-RCO-IQ3_S-00002-of-00002.gguf'
foreach ($f in $model, $part2) {
    if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f - run .\nvidia\download-models.ps1 -Only moe" }
}
$exe = Find-LlamaExe 'llama-bench'
if (-not $DryRun -and (Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue)) {
    throw 'llama-server or llama-bench is running and holds GPU memory. Stop it first.'
}

$csv = Join-Path $OutDir "sweep-$stamp.csv"
$logDir = Join-Path $OutDir "sweep-$stamp-logs"
if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
$vramIdle = Get-VramUsedMiB
# Rough projection only; .\nvidia\find-max-ctx.ps1 measures the real server. Per token: the KV cache, ~10.9 KB
# with q8_0 (10 of the 41 layers use full attention, 2 KV heads x 256 dims, K and V, 34 bytes per 32
# values). The real server grows ~16.4 KB/token (it also caches the sparse-attention indexer), but
# llama-bench's peak at a small context starts higher than the server's, which roughly cancels out:
# with the KV-only figure the projection was ~0.7 GiB on the safe side of find-max-ctx.ps1 (2026-12-17).
$kvBytesPerToken = @{ q8_0 = 10 * 2 * 256 * 2 * 34 / 32; f16 = 10 * 2 * 256 * 2 * 2 }
$benchCtx = ($Depth | Measure-Object -Maximum).Maximum + $Prompt + $Gen
Write-Host "VRAM: $vramIdle of $vramTotal MiB in use before benchmarking (desktop and other apps)."

# Runs one configuration; returns its score object (and writes its rows to the CSV).
function Invoke-Config([string]$Stage, [hashtable]$C) {
    $name = "ncmoe$($C.ncmoe)-ub$($C.ub)-t$($C.t)-kv$($C.kv)"
    $a = @('-m', $model, '-ngl', '99', '-ot', 'per_layer_token_embd=CPU', '-lzm', 'on', '-lm', 'dio',
           '-fa', 'on', '-ctk', $C.kv, '-ctv', $C.kv, '-ncmoe', $C.ncmoe,
           '-ub', $C.ub, '-b', [Math]::Max(2048, $C.ub),
           '-p', $Prompt, '-n', $Gen, '-d', ($Depth -join ','), '-r', $Reps, '-o', 'jsonl')
    if ($C.t -gt 0) { $a += '-t', $C.t }
    if ($DryRun) { Write-Host "[$Stage] $exe $($a -join ' ')"; return $null }

    $cpu = Get-CpuBusyPct
    if ($cpu -ge 10) { Write-Warning "CPU is $cpu% busy before $name; its generation speed may read low." }
    Write-Host "[$Stage] $name ..." -NoNewline
    $out = Join-Path $logDir "$name.jsonl"
    $err = Join-Path $logDir "$name.log"
    $p = Start-Process -FilePath $exe -ArgumentList $a -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $p.Handle   # keeps ExitCode readable after exit
    $peak = 0
    while (-not $p.HasExited) {
        $u = Get-VramUsedMiB
        if ($u -gt $peak) { $peak = $u }
        Start-Sleep -Milliseconds 1000
    }
    $p.WaitForExit()

    $tests = @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    if ($p.ExitCode -ne 0 -or $tests.Count -eq 0) {
        $why = (Get-Content -LiteralPath $err -ErrorAction SilentlyContinue | Select-String -Pattern 'out of memory|failed|error' | Select-Object -Last 1)
        Write-Host " FAILED (exit $($p.ExitCode)) $why"
        [pscustomobject]@{ stage = $Stage; ncmoe = $C.ncmoe; ubatch = $C.ub; threads = $C.t; kv = $C.kv; depth = ''
                           pp_tps = ''; tg_tps = ''; step_s = ''; peak_vram_mib = $peak; projected_vram_mib = ''; cpu_busy_pct = $cpu; status = 'failed' } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Append
        return $null
    }

    $steps = @()
    foreach ($d in $Depth) {
        $pp = ($tests | Where-Object { $_.n_depth -eq $d -and $_.n_prompt -gt 0 -and $_.n_gen -eq 0 } | Select-Object -First 1).avg_ts
        $tg = ($tests | Where-Object { $_.n_depth -eq $d -and $_.n_gen -gt 0 -and $_.n_prompt -eq 0 } | Select-Object -First 1).avg_ts
        $step = if ($pp -and $tg) { $StepPrompt / $pp + $StepGen / $tg } else { $null }
        if ($step) { $steps += $step }
        $status = if ($peak -ge $vramTotal - 300) { 'ok, VRAM nearly full' } else { 'ok' }
        [pscustomobject]@{ stage = $Stage; ncmoe = $C.ncmoe; ubatch = $C.ub; threads = $C.t; kv = $C.kv; depth = $d
                           pp_tps = [Math]::Round($pp, 1); tg_tps = [Math]::Round($tg, 2)
                           step_s = if ($step) { [Math]::Round($step, 1) } else { '' }
                           peak_vram_mib = $peak
                           projected_vram_mib = [int]($peak + [Math]::Max(0, $ServerCtx - $benchCtx) * $kvBytesPerToken[$C.kv] / 1MB)
                           cpu_busy_pct = $cpu; status = $status } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Append
    }
    $score = ($steps | Measure-Object -Average).Average
    $projected = [int]($peak + [Math]::Max(0, $ServerCtx - $benchCtx) * $kvBytesPerToken[$C.kv] / 1MB)
    $fits = $projected -le $vramTotal - $HeadroomMiB
    Write-Host (" step {0:N1} s, peak VRAM {1} MiB, at -Ctx {2}: ~{3} MiB{4}" -f $score, $peak, $ServerCtx, $projected, $(if ($fits) { '' } else { ' (too much)' }))
    [pscustomobject]@{ Config = $C.Clone(); Score = $score; Peak = $peak; Projected = $projected; Fits = $fits }
}

$base = @{ ncmoe = $BaseCpuMoeLayers; ub = $BaseUBatch; t = $BaseThreads; kv = $BaseCacheType }
$values = @{ ncmoe = $CpuMoeLayers; ubatch = $UBatch; threads = $Threads; kv = $CacheType }
$key = @{ ncmoe = 'ncmoe'; ubatch = 'ub'; threads = 't'; kv = 'kv' }
$done = @{}   # configurations already measured, so stages don't repeat them

foreach ($stage in $Stages) {
    $results = foreach ($v in $values[$stage]) {
        $c = $base.Clone(); $c[$key[$stage]] = $v
        $id = "$($c.ncmoe)/$($c.ub)/$($c.t)/$($c.kv)"
        if ($done.ContainsKey($id)) { $done[$id]; continue }
        $r = Invoke-Config $stage $c
        if ($r) { $done[$id] = $r; $r }
    }
    if ($DryRun) { continue }
    $best = $results | Where-Object { $_.Score -and $_.Fits } | Sort-Object Score | Select-Object -First 1
    if (-not $best) { Write-Warning "No configuration in stage '$stage' ran and fits -Ctx $ServerCtx; keeping the previous base."; continue }
    $base = $best.Config
    Write-Host ("  best {0}: {1} -> step {2:N1} s" -f $stage, $best.Config[$key[$stage]], $best.Score) -ForegroundColor Green
}
if ($DryRun) { return }

$launch = "-CpuMoeLayers $($base.ncmoe) -UBatch $($base.ub) -CacheType $($base.kv)"
if ($base.t -gt 0) { $launch += " -Threads $($base.t)" }
Write-Host ''
Write-Host "Results: $csv"
Write-Host "Fastest settings that fit -Ctx $ServerCtx, for .\nvidia\launch-qwen.ps1: -Ctx $ServerCtx $launch"
Write-Host 'The VRAM projection is an estimate. Confirm with the real server: start it with these settings,'
Write-Host 'use it for a while, then run .\nvidia\bench.ps1 -Mode server and check nvidia-smi.'

<#
.SYNOPSIS
  Benchmark the Qwen4-35B-A3B setup (Vulkan, or SYCL with -Backend sycl) on the Arc 140T iGPU to tune .\intel\launch-qwen.ps1.

.DESCRIPTION
  -Mode sweep (default). Stop llama-server first: this needs the GPU and the RAM to itself.
    Runs llama-bench once per configuration (a configuration that runs out of memory fails alone),
    changing one setting per stage, in this order:
      ncmoe    -CpuMoeLayers values   (experts kept off the GPU; relieves the GPU limit, not total RAM)
      ubatch   -UBatch values         (prompt-processing batch; bigger = faster prompts, bigger compute buffer)
      threads  -Threads values        (CPU threads for the CPU-side work)
      kv       -CacheType values      (KV cache type; f16 doubles its memory)
    For each configuration it records prompt (pp) and generation (tg) tokens/s at every -Depth, the
    peak GPU memory in use, that peak projected to a server running at -ServerCtx, and the lowest free
    system RAM seen. Each configuration is scored by the time of a typical Claude Code step: reading
    -StepPrompt new tokens plus writing -StepGen tokens, averaged over the depths. The fastest one
    whose projected GPU memory stays under -GpuLimitMiB minus -HeadroomMiB becomes the base for the
    next stage. At the end it prints the launcher arguments for the winner.
    llama-bench has no --ple, so it reads the IQ4_NL engram table in part 2 even if you serve with
    -Engram q8. That table is read from disk on the CPU either way, so the speeds still apply.
    It has no speculative decoding either (launch-qwen.ps1 -Spec): use -Mode server to measure that.

  -Mode server. Measures the server you are running, with your real launcher settings:
    1. a cold chat request with a -ServerPrompt token user message (prompt reading speed),
    2. a follow-up turn adding about -StepPrompt tokens (how much of the cache is reused, and
       generation speed at that depth).
    With -Parallel 1 this replaces the conversation cached in the server, so the next Claude Code
    request re-reads its whole prompt once.

  Results go to intel\bench-results\ as CSV.

  Memory on this machine: the iGPU has no VRAM of its own. "GPU memory" is system RAM that Windows lends
  to it (the 'Shared Usage' GPU counter), so the model, the KV cache and Windows itself all compete for
  the same 32 GB. Two limits matter:
    -GpuLimitMiB   what the GPU can address (18343 MiB with Vulkan, 16384 with SYCL)
    -MinFreeRamMiB a safety stop. Running out of RAM froze this PC before, so if free RAM drops below
                   this while a test runs, the test is killed and recorded as 'aborted: low RAM'.

.EXAMPLE
  .\intel\bench.ps1                                    # all four stages
  .\intel\bench.ps1 -Stages ncmoe -CpuMoeLayers 0,2,4
  .\intel\bench.ps1 -Depth 0,16384,32768 -Reps 3       # slower, closer to long sessions
  .\intel\bench.ps1 -DryRun                            # print the llama-bench commands only
  .\intel\bench.ps1 -Stages ubatch,threads -BaseCpuMoeLayers 2   # keep the experts setting you already know
  .\intel\bench.ps1 -Stages kv -Backend sycl            # the same model on the SYCL build
  .\intel\bench.ps1 -Mode server -Label 'ncmoe2 ctx64k'
#>
param(
    [ValidateSet('sweep', 'server')][string]$Mode = 'sweep',
    # Which build of llama.cpp to benchmark (build with .\intel\build.ps1 -Backend <name>).
    [ValidateSet('vulkan', 'sycl')][string]$Backend = 'vulkan',

    # --- sweep ---
    [ValidateSet('ncmoe', 'ubatch', 'threads', 'kv')][string[]]$Stages = @('ncmoe', 'ubatch', 'threads', 'kv'),
    [int[]]$CpuMoeLayers = @(0, 2, 4, 6),
    [int[]]$UBatch = @(256, 512, 1024),
    # The Core Ultra 9 285H has 6 P-cores + 8 E-cores + 2 low-power E-cores (16 threads).
    [int[]]$Threads = @(6, 8, 14),
    [ValidateSet('q8_0', 'f16')][string[]]$CacheType = @('q8_0', 'f16'),
    # Starting values for the settings a stage does not sweep. Threads 0 = llama.cpp default.
    [int]$BaseCpuMoeLayers = 0,
    [int]$BaseUBatch = 512,
    [int]$BaseThreads = 0,
    [ValidateSet('q8_0', 'f16')][string]$BaseCacheType = 'f16',
    # Context already filled when each test runs. Deeper is slower to run but closer to real sessions.
    [int[]]$Depth = @(0, 16384),
    [int]$Prompt = 1024,     # tokens per prompt-processing test
    [int]$Gen = 64,          # tokens per generation test
    [int]$Reps = 2,          # repetitions per test
    # Context size you serve with (launch-qwen.ps1 -Ctx). llama-bench only allocates what its tests need,
    # so the KV cache for the rest is added to each configuration's measured GPU memory; a configuration
    # is only picked if that projection stays under -GpuLimitMiB minus -HeadroomMiB.
    [int]$ServerCtx = 32768,
    [int]$GpuLimitMiB = 0,   # 0 = the limit of the -Backend
    [int]$HeadroomMiB = 512,
    [int]$MinFreeRamMiB = 1500,
    [switch]$DryRun,

    # --- scoring (sweep) and follow-up size (server): a typical Claude Code step ---
    [int]$StepPrompt = 2000,
    [int]$StepGen = 300,

    # --- server ---
    [string]$Server = 'http://127.0.0.1:8080',
    [int]$ServerPrompt = 8000,
    [string]$Label = '',

    [string]$OutDir = (Join-Path $PSScriptRoot 'bench-results')
)

. "$PSScriptRoot\common.ps1"
if ($GpuLimitMiB -le 0) { $GpuLimitMiB = Get-GpuLimitMiB $Backend }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# Average CPU use over a few seconds. Generation leans on the CPU for whatever is kept off the GPU, so a
# busy CPU (a download being hashed, a virus scan, a build) makes a configuration look slower than it is.
function Get-CpuBusyPct {
    $s = 1..3 | ForEach-Object {
        (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        Start-Sleep -Milliseconds 700
    }
    [int](($s | Measure-Object -Average).Average)
}

$ramTotal = Get-TotalRamMiB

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

    # Realistic text: this repo's C++ sources. Sized with the server's tokenizer.
    $repo = Join-Path (Split-Path -Parent $PSScriptRoot) 'llama.cpp'
    $pool = (Get-ChildItem -Path (Join-Path $repo 'tools\server'), (Join-Path $repo 'common') -Filter *.cpp -File |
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
    $r1 = Invoke-Json '/v1/chat/completions' @{ messages = $msgs; max_tokens = $StepGen; temperature = 0.7 }
    $msgs += @{ role = 'assistant'; content = [string]$r1.choices[0].message.content }
    $msgs += @{ role = 'user'; content = "Now this part.`n`n$text2" }
    Write-Host "Request 2: follow-up adding ~$StepPrompt tokens..."
    $r2 = Invoke-Json '/v1/chat/completions' @{ messages = $msgs; max_tokens = $StepGen; temperature = 0.7 }
    $gpuMem = Get-GpuMemMiB
    $freeRam = Get-FreeRamMiB

    $rows = foreach ($p in @(@{ n = 'cold'; r = $r1 }, @{ n = 'follow-up'; r = $r2 })) {
        $t = $p.r.timings
        [pscustomobject]@{
            time = $stamp; label = $Label; request = $p.n; n_ctx = $nCtx
            cached_tokens = $t.cache_n; prompt_tokens = $t.prompt_n
            prompt_s = [Math]::Round($t.prompt_ms / 1000, 1); prompt_tps = [Math]::Round($t.prompt_per_second, 1)
            gen_tokens = $t.predicted_n; gen_tps = [Math]::Round($t.predicted_per_second, 2)
            gpu_mem_mib = $gpuMem; free_ram_mib = $freeRam; ram_total_mib = $ramTotal
        }
    }
    $rows | Format-Table -AutoSize
    if ($rows[1].cached_tokens -lt $rows[0].cached_tokens + $rows[0].prompt_tokens * 0.9) {
        Write-Warning 'The follow-up re-read most of the prompt: the server did not reuse its cache.'
    }
    if ($freeRam -lt $MinFreeRamMiB * 2) {
        Write-Warning "Free RAM is low ($freeRam of $ramTotal MiB). The machine is close to the limit that froze it before."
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
    if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f - run .\scripts\download-models.ps1 -Only uncensored" }
}
$exe = Join-Path (Get-BuildDir $Backend) 'bin\llama-bench.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "$exe not found (run .\intel\build.ps1 -Backend $Backend)" }
if (-not $DryRun -and (Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue)) {
    throw 'llama-server or llama-bench is running and holds GPU memory. Stop it first.'
}
if (-not $DryRun) {
    Use-BackendRuntime $Backend
    if ($Backend -eq 'sycl') { $env:ONEAPI_DEVICE_SELECTOR = 'level_zero:0' }
}

$csv = Join-Path $OutDir "sweep-$Backend-$stamp.csv"
$logDir = Join-Path $OutDir "sweep-$Backend-$stamp-logs"
if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
$gpuIdle = if ($DryRun) { 0 } else { Get-GpuMemMiB }
# Rough projection only; .\intel\find-max-ctx.ps1 measures the real server. Per token: the KV cache, ~10.9 KB
# with q8_0 (10 of the 41 layers use full attention, 2 KV heads x 256 dims, K and V, 34 bytes per 32
# values). The CUDA sweep found the real server grows ~16.4 KB/token (it also caches the sparse-attention
# indexer) but that llama-bench's peak starts higher than the server's, which roughly cancels out.
# Confirm the final choice with find-max-ctx.ps1 here too.
$kvBytesPerToken = @{ q8_0 = 10 * 2 * 256 * 2 * 34 / 32; f16 = 10 * 2 * 256 * 2 * 2 }
$benchCtx = ($Depth | Measure-Object -Maximum).Maximum + $Prompt + $Gen
Write-Host "GPU memory: $gpuIdle MiB in use before benchmarking (desktop and other apps). Limit $GpuLimitMiB MiB; RAM $(Get-FreeRamMiB) of $ramTotal MiB free."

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
    $minFree = [int]::MaxValue
    $aborted = $false
    while (-not $p.HasExited) {
        $u = Get-GpuMemMiB
        if ($u -gt $peak) { $peak = $u }
        $f = Get-FreeRamMiB
        if ($f -lt $minFree) { $minFree = $f }
        if ($f -lt $MinFreeRamMiB) {
            $aborted = $true
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            break
        }
        Start-Sleep -Milliseconds 1000
    }
    $p.WaitForExit()
    # Let Windows hand the memory back before the next test.
    for ($i = 0; $i -lt 30 -and (Get-GpuMemMiB) -gt $gpuIdle + 500; $i++) { Start-Sleep -Seconds 1 }

    $tests = @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    if ($aborted -or $p.ExitCode -ne 0 -or $tests.Count -eq 0) {
        $status = if ($aborted) { 'aborted: low RAM' } else { 'failed' }
        $why = (Get-Content -LiteralPath $err -ErrorAction SilentlyContinue | Select-String -Pattern 'out of memory|failed|error' | Select-Object -Last 1)
        Write-Host " $($status.ToUpper()) (exit $($p.ExitCode), min free RAM $minFree MiB) $why"
        [pscustomobject]@{ stage = $Stage; ncmoe = $C.ncmoe; ubatch = $C.ub; threads = $C.t; kv = $C.kv; depth = ''
                           pp_tps = ''; tg_tps = ''; step_s = ''; peak_gpu_mib = $peak; projected_gpu_mib = ''
                           min_free_ram_mib = $minFree; cpu_busy_pct = $cpu; status = $status } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Append
        return $null
    }

    $projected = [int]($peak + [Math]::Max(0, $ServerCtx - $benchCtx) * $kvBytesPerToken[$C.kv] / 1MB)
    $steps = @()
    foreach ($d in $Depth) {
        $pp = ($tests | Where-Object { $_.n_depth -eq $d -and $_.n_prompt -gt 0 -and $_.n_gen -eq 0 } | Select-Object -First 1).avg_ts
        $tg = ($tests | Where-Object { $_.n_depth -eq $d -and $_.n_gen -gt 0 -and $_.n_prompt -eq 0 } | Select-Object -First 1).avg_ts
        $step = if ($pp -and $tg) { $StepPrompt / $pp + $StepGen / $tg } else { $null }
        if ($step) { $steps += $step }
        $status = if (($peak - $gpuIdle) -ge $GpuLimitMiB - 300) { 'ok, GPU memory nearly full' } else { 'ok' }
        [pscustomobject]@{ stage = $Stage; ncmoe = $C.ncmoe; ubatch = $C.ub; threads = $C.t; kv = $C.kv; depth = $d
                           pp_tps = [Math]::Round($pp, 1); tg_tps = [Math]::Round($tg, 2)
                           step_s = if ($step) { [Math]::Round($step, 1) } else { '' }
                           peak_gpu_mib = $peak; projected_gpu_mib = $projected
                           min_free_ram_mib = $minFree; cpu_busy_pct = $cpu; status = $status } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Append
    }
    $score = ($steps | Measure-Object -Average).Average
    # The counter covers the whole machine (desktop and other apps too), which the limit does not.
    $fits = ($projected - $gpuIdle) -le $GpuLimitMiB - $HeadroomMiB
    Write-Host (" step {0:N1} s, peak GPU {1} MiB, at -Ctx {2}: ~{3} MiB{4}, min free RAM {5} MiB" -f $score, $peak, $ServerCtx, $projected, $(if ($fits) { '' } else { ' (too much)' }), $minFree)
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

$launch = "-Backend $Backend -CpuMoeLayers $($base.ncmoe) -UBatch $($base.ub) -CacheType $($base.kv)"
if ($base.t -gt 0) { $launch += " -Threads $($base.t)" }
Write-Host ''
Write-Host "Results: $csv"
Write-Host "Fastest settings that fit -Ctx $ServerCtx, for .\intel\launch-qwen.ps1: -Ctx $ServerCtx $launch"
Write-Host 'The memory projection is an estimate. Confirm the context size with .\intel\find-max-ctx.ps1 (same settings), then use'
Write-Host 'the real server for a while and run .\intel\bench.ps1 -Mode server.'

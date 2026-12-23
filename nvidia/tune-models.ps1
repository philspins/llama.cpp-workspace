<#
.SYNOPSIS
  Tune launch-flint.ps1, launch-loyal.ps1 and launch-muse.ps1 for this machine, then run reasoning benchmarks on the
  tuned settings (and on the current Qwen4 settings, for comparison).

.DESCRIPTION
  Stop llama-server first, or pass -WaitForGpu to start once the GPU is free (for example after the
  quality evals). Everything runs on -Port (default 8090), so it can't be mistaken for your normal server.

  Phase "tune" (flint, loyal, muse). Starts the real server through its launcher once per configuration,
  then times it with .\nvidia\bench.ps1 -Mode server, twice on the same server:
    summarize  a ~-ServerPrompt token prompt, then a follow-up adding -StepPrompt tokens
    edit       the same, but the model repeats the code with comments added: output that copies the
               prompt, as Claude Code's Edit and Write calls do. Speculative decoding gains most here.
  A configuration's score is the time of a Claude Code step (-StepPrompt new tokens read plus -StepGen
  written, at the follow-up's speeds), averaged over the two tasks. It only counts if it loads and its
  VRAM peak leaves -HeadroomMiB free. Stages change one setting at a time and keep the fastest:
    flint  placement  -CpuMoeLayers 32..42, and -MoeCacheFit (which needs -Spec ngram)
           spec       none, ngram, dflash2, dflash2+ngram
           draft      -SpecDraftMax 2..5 (when the draft model won)
           placement2 -CpuMoeLayers around the best, now that the speculative setup is fixed
           ubatch, threads, kv
    loyal  ubatch, spec (none, ngram), kv
    muse   spec (none, ngram, dflash2, dflash2+ngram), draft (-SpecDraftMax 4, 8, 15), ubatch, kv
  All at -FlintCtx / -LoyalCtx / -MuseCtx tokens of context, with the launchers' vision projector
  loaded (on the CPU). Then a context stage starts the winner at each of -CtxSizes and measures it
  with a prompt filling 3/4 of that context, so you see how fast it runs deep into a long session.
  When a size does not fit, Flint moves expert layers to RAM and Muse drops its draft model
  (dflash2 -> ngram) until it does.

  Phase "extras" (flint only, not run by default). Starts from flint-best.json and measures with a
  prompt filling 3/4 of the context, as the context stage does. Stages, each kept only when it is
  2% faster (vcache: 5%) and still fits:
    cpu        one thread per P-core or all P-core threads (pinned), or high priority
    vcache     -CacheTypeV q4_0 with the same and with one fewer -CpuMoeLayers
    tensors    one or two expert tensors of the last RAM layer kept in VRAM (-GpuTensors)
  Results go to flint-extras.csv; a winner replaces flint-best.json.

  Phase "eval" (flint, loyal, muse, qwen). Starts each model with its tuned settings (Qwen4 with the
  quality-eval settings from evals\serve-eval.ps1) and runs evals\reason-eval.py: AIME 2026, a MATH-500
  subset and an MMLU-Pro subset, thinking on, up to 32K tokens per answer. It reports accuracy and how
  often the reasoning hits the limit, loops or ends without an answer.
  Roughly 3-6 hours per model, mostly AIME. -AimeLimit, -MathLimit and -MmluProLimit shorten it.

  Results go to -OutDir (default nvidia\tune-results): <model>-tune.csv, <model>-context.csv,
  <model>-best.json, reason\<model>\ and report.md. Run it again to continue: measured configurations
  and answered questions are skipped (-Fresh starts over).

.EXAMPLE
  .\nvidia\tune-models.ps1 -WaitForGpu                   # everything, once the GPU is free
  .\nvidia\tune-models.ps1 -Models flint -Phases tune    # tune Flint only
  .\nvidia\tune-models.ps1 -Phases eval -AimeLimit 10 -MathLimit 50 -MmluProLimit 70   # a shorter eval
#>
param(
    [ValidateSet('flint', 'loyal', 'muse', 'qwen')][string[]]$Models = @('flint', 'loyal', 'muse', 'qwen'),
    [ValidateSet('tune', 'extras', 'eval')][string[]]$Phases = @('tune', 'eval'),
    [int]$Port = 8090,
    [int]$HeadroomMiB = 512,
    # Context the speed stages run at (the size you plan to serve).
    [int]$FlintCtx = 131072,
    [int]$LoyalCtx = 98304,
    [int]$MuseCtx = 65536,
    [int[]]$CtxSizes = @(65536, 98304, 131072, 196608, 262144),
    # A Claude Code step, as in bench.ps1.
    [int]$ServerPrompt = 20000,
    [int]$StepPrompt = 2000,
    [int]$StepGen = 400,
    # Reasoning eval.
    [string]$Suites = 'aime26,math500,mmlupro',
    [int]$AimeLimit = 0,
    [int]$MathLimit = 100,
    [int]$MmluProLimit = 140,
    [int]$MaxTokens = 32768,
    # Thinking budget during the eval. -1 = none, to see the model's own reasoning length and loops.
    [int]$EvalReasoningBudget = -1,
    [switch]$WaitForGpu,
    [switch]$Fresh,
    [int]$LoadTimeoutSec = 900,
    [string]$Python = (Join-Path (Split-Path -Parent $PSScriptRoot) 'evals\work\lmeval-venv\Scripts\python.exe'),
    [string]$OutDir = (Join-Path $PSScriptRoot 'tune-results')
)

. "$PSScriptRoot\common.ps1"

$ws = Split-Path -Parent $PSScriptRoot
$base = "http://127.0.0.1:$Port"
$bench = Join-Path $PSScriptRoot 'bench.ps1'
$launchers = @{ flint = 'launch-flint.ps1'; loyal = 'launch-loyal.ps1'; muse = 'launch-muse.ps1'; qwen = 'launch-qwen.ps1' }
if ($Phases -contains 'eval' -and -not (Test-Path -LiteralPath $Python)) { throw "Python with 'datasets' not found: $Python (see evals\)." }
if ($Fresh -and (Test-Path -LiteralPath $OutDir)) { Remove-Item -LiteralPath $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$logDir = Join-Path $OutDir 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Get-VramMiB([string]$Field = 'memory.used') {
    $v = try { & nvidia-smi.exe "--query-gpu=$Field" --format=csv,noheader,nounits 2>$null | Select-Object -First 1 } catch { $null }
    if ("$v" -match '^\s*\d+\s*$') { [int]$v } else { 0 }
}
function Get-CpuBusyPct {
    $s = 1..3 | ForEach-Object {
        (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        Start-Sleep -Milliseconds 700
    }
    [int](($s | Measure-Object -Average).Average)
}
function Test-GpuBusy { [bool](Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue) }

if (Test-GpuBusy) {
    if (-not $WaitForGpu) { throw 'llama-server or llama-bench is running and holds GPU memory. Stop it first, or pass -WaitForGpu.' }
    Write-Host "$(Get-Date -Format t) Waiting for llama-server/llama-bench to stop (checked every minute)..."
    # Two free checks in a row: evals\serve-eval.ps1 restarts its server 10 s after it stops.
    $free = 0
    while ($free -lt 2) {
        Start-Sleep -Seconds 60
        if (Test-GpuBusy) { $free = 0 } else { $free++ }
    }
    Write-Host "$(Get-Date -Format t) The GPU is free."
}
$vramTotal = Get-VramMiB 'memory.total'
if (-not $vramTotal) { throw 'nvidia-smi did not answer; it is needed to measure VRAM.' }
$vramIdle = Get-VramMiB
Write-Host "VRAM: $vramIdle of $vramTotal MiB in use before starting (desktop and other apps)."

# --- configurations: hashtables of launcher parameters; $true = a switch ---
function Format-Config([hashtable]$C) {
    ($C.Keys | Sort-Object | ForEach-Object { if ($C[$_] -is [bool]) { "-$_" } else { "-$_ $($C[$_])" } }) -join ' '
}
function ConvertTo-LauncherArgs([hashtable]$C) {
    $a = @()
    foreach ($k in ($C.Keys | Sort-Object)) {
        if ($C[$k] -is [bool]) { if ($C[$k]) { $a += "-$k" } }
        else { $a += "-$k"; $a += "$($C[$k])" }
    }
    $a
}

function Stop-TestServer($Wrapper) {
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" |
        Where-Object { $_.CommandLine -match "--port\s+$Port(\s|$)" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($Wrapper -and -not $Wrapper.HasExited) { Stop-Process -Id $Wrapper.Id -Force -ErrorAction SilentlyContinue }
    for ($i = 0; $i -lt 30 -and (Get-VramMiB) -gt $vramIdle + 300; $i++) { Start-Sleep -Seconds 1 }
}

# Starts a launcher on -Port. Returns the wrapper process, or $null with $script:loadError set.
function Start-TestServer([string]$Model, [hashtable]$C, [string]$Log) {
    $launcher = Join-Path $PSScriptRoot $launchers[$Model]
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$launcher`"", '-Port', $Port, '-ListenHost', '127.0.0.1') +
               (ConvertTo-LauncherArgs $C | ForEach-Object { if ("$_" -match '\s') { "`"$_`"" } else { $_ } })
    $w = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -PassThru `
                       -RedirectStandardOutput "$Log.out.log" -RedirectStandardError "$Log.err.log"
    $deadline = (Get-Date).AddSeconds($LoadTimeoutSec)
    while (-not $w.HasExited -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        try { if ((Invoke-WebRequest -Uri "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200) { return $w } } catch { }
    }
    $script:loadError = (Get-Content "$Log.err.log", "$Log.out.log" -ErrorAction SilentlyContinue |
                         Select-String -Pattern 'out of memory|failed|error|Missing' | Select-Object -Last 1)
    Stop-TestServer $w
    $null
}

# Runs a PowerShell script in a child process; output to $Log. Returns its exit code.
function Invoke-Child([string]$Script, [string[]]$Arguments, [string]$Log) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments 2>&1 | ForEach-Object { "$_" } | Out-File -LiteralPath $Log -Append -Encoding utf8 }
    finally { $ErrorActionPreference = $prev }
    $LASTEXITCODE
}

# --- tuning ---
$csvCols = 'model', 'stage', 'config', 'status', 'vram_loaded_mib', 'vram_peak_mib', 'cold_pp_tps', 'pp_tps',
           'tg_tps', 'tg_edit_tps', 'step_s', 'cpu_busy_pct', 'time'

# Measures one configuration (or returns the earlier result from the CSV). $Deep: one summarize run
# with a prompt filling 3/4 of the context, for the context stage.
function Measure-Config([string]$Model, [string]$Stage, [hashtable]$C, [string]$Csv, [switch]$Deep) {
    $cfg = Format-Config $C
    $old = $script:measured["$Csv|$cfg"]
    if ($old) { return $old }

    $name = '{0}-{1:D3}' -f $Model, $script:runNo++
    $dir = Join-Path $logDir $name
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $cpu = Get-CpuBusyPct
    for ($i = 0; $i -lt 8 -and $cpu -ge 15; $i++) { Start-Sleep -Seconds 15; $cpu = Get-CpuBusyPct }
    if ($cpu -ge 15) { Write-Warning "CPU is $cpu% busy; generation speeds may read low." }
    Write-Host ("[{0} {1}] {2} ..." -f $Model, $Stage, $cfg) -NoNewline

    $row = [ordered]@{}; foreach ($k in $csvCols) { $row[$k] = '' }
    $row.model = $Model; $row.stage = $Stage; $row.config = $cfg; $row.cpu_busy_pct = $cpu; $row.time = Get-Date -Format s
    $w = Start-TestServer $Model $C (Join-Path $dir 'server')
    if (-not $w) {
        $row.status = 'load failed'
        Write-Host " load failed $($script:loadError)"
    } else {
        $row.vram_loaded_mib = Get-VramMiB
        $peak = $row.vram_loaded_mib
        $tasks = if ($Deep) { @('summarize') } else { @('summarize', 'edit') }
        $prompt = if ($Deep) { [int]($C.Ctx * 3 / 4) } else { $ServerPrompt }
        $ok = $true
        foreach ($t in $tasks) {
            $code = Invoke-Child $bench @('-Mode', 'server', '-Server', $base, '-OutDir', $dir, '-Task', $t, '-Label', $name,
                                          '-ServerPrompt', $prompt, '-StepPrompt', $StepPrompt, '-StepGen', $StepGen) (Join-Path $dir 'bench.log')
            $peak = [Math]::Max($peak, (Get-VramMiB))
            if ($code -ne 0) { $ok = $false; break }
        }
        Stop-TestServer $w
        # No server.csv when the server crashed mid-run (e.g. out of VRAM on a long prompt).
        $serverCsv = Join-Path $dir 'server.csv'
        $rows = if (Test-Path -LiteralPath $serverCsv) { @(Import-Csv -LiteralPath $serverCsv) } else { @() }
        $cold = $rows | Where-Object { $_.request -eq 'cold' -and $_.label -eq $name } | Select-Object -First 1
        $sum = $rows | Where-Object { $_.request -eq 'follow-up' -and $_.label -eq $name } | Select-Object -First 1
        $edit = $rows | Where-Object { $_.request -eq 'follow-up' -and $_.label -eq "$name [edit]" } | Select-Object -First 1
        $row.vram_peak_mib = $peak
        if (-not $ok -or -not $sum -or ($tasks -contains 'edit' -and -not $edit)) {
            $row.status = 'bench failed'
            Write-Host " bench failed (see $dir\bench.log)"
        } else {
            $row.cold_pp_tps = $cold.prompt_tps
            $row.pp_tps = $sum.prompt_tps
            $row.tg_tps = $sum.gen_tps
            $steps = @($StepPrompt / [double]$sum.prompt_tps + $StepGen / [double]$sum.gen_tps)
            if ($edit) {
                $row.tg_edit_tps = $edit.gen_tps
                $steps += $StepPrompt / [double]$edit.prompt_tps + $StepGen / [double]$edit.gen_tps
            }
            $row.step_s = [Math]::Round(($steps | Measure-Object -Average).Average, 2)
            $row.status = if ($peak -le $vramTotal - $HeadroomMiB) { 'fits' } else { 'too little headroom' }
            Write-Host (" {0}: step {1} s, gen {2}/{3} t/s (summarize/edit), prompt {4} t/s, VRAM {5} MiB" -f `
                $row.status, $row.step_s, $row.tg_tps, $row.tg_edit_tps, $row.cold_pp_tps, $peak)
        }
    }
    $r = [pscustomobject]$row
    $r | Export-Csv -LiteralPath $Csv -NoTypeInformation -Append
    $script:measured["$Csv|$cfg"] = $r
    $r
}

function Get-Score($R) { if ($R.status -eq 'fits' -and "$($R.step_s)") { [double]$R.step_s } else { [double]::MaxValue } }

# Stages: name -> scriptblock turning the current best configuration into candidates.
function Get-Stages([string]$Model) {
    if ($Model -eq 'flint') {
        [ordered]@{
            placement  = { param($b)
                foreach ($n in 32, 34, 36, 38, 40, 42) { $c = $b.Clone(); $c.CpuMoeLayers = $n; $c }
                $c = $b.Clone(); 'CpuMoeLayers', 'Threads', 'UBatch' | ForEach-Object { $c.Remove($_) }
                $c.MoeCacheFit = $true; $c.Spec = 'ngram'; $c.Remove('SpecDraftMax'); $c }
            spec       = { param($b)
                $opts = if ($b.MoeCacheFit) { 'none', 'ngram' } else { 'none', 'ngram', 'dflash2', 'dflash2+ngram' }
                foreach ($s in $opts) { $c = $b.Clone(); $c.Spec = $s; if ($s -like 'dflash2*') { $c.SpecDraftMax = 3 } else { $c.Remove('SpecDraftMax') }; $c } }
            draft      = { param($b)
                if ($b.Spec -like 'dflash2*') { foreach ($n in 2, 3, 4, 5) { $c = $b.Clone(); $c.SpecDraftMax = $n; $c } } }
            placement2 = { param($b)
                if (-not $b.MoeCacheFit) { foreach ($d in -2, -1, 0, 1) { $c = $b.Clone(); $c.CpuMoeLayers = $b.CpuMoeLayers + $d; $c } } }
            ubatch     = { param($b) foreach ($n in 1024, 2048, 4096) { $c = $b.Clone(); $c.UBatch = $n; $c } }
            threads    = { param($b) foreach ($n in 16, 24, 32) { $c = $b.Clone(); $c.Threads = $n; $c } }
            kv         = { param($b) foreach ($t in 'q8_0', 'f16') { $c = $b.Clone(); $c.CacheType = $t; $c } }
        }
    } elseif ($Model -eq 'muse') {
        [ordered]@{
            spec   = { param($b)
                foreach ($s in 'none', 'ngram', 'dflash2', 'dflash2+ngram') { $c = $b.Clone(); $c.Spec = $s; if ($s -like 'dflash2*') { $c.SpecDraftMax = 15 } else { $c.Remove('SpecDraftMax') }; $c } }
            draft  = { param($b)
                if ($b.Spec -like 'dflash2*') { foreach ($n in 4, 8, 15) { $c = $b.Clone(); $c.SpecDraftMax = $n; $c } } }
            ubatch = { param($b) foreach ($n in 256, 512, 1024) { $c = $b.Clone(); $c.UBatch = $n; $c } }
            kv     = { param($b) foreach ($t in 'q8_0', 'f16') { $c = $b.Clone(); $c.CacheType = $t; $c } }
        }
    } else {
        [ordered]@{
            ubatch = { param($b) foreach ($n in 512, 1024, 2048) { $c = $b.Clone(); $c.UBatch = $n; $c } }
            spec   = { param($b) foreach ($s in 'none', 'ngram') { $c = $b.Clone(); $c.Spec = $s; $c } }
            kv     = { param($b) foreach ($t in 'q8_0', 'f16') { $c = $b.Clone(); $c.CacheType = $t; $c } }
        }
    }
}

function Read-Best([string]$Model) {
    $f = Join-Path $OutDir "$Model-best.json"
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    $h = @{}
    (Get-Content -LiteralPath $f -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }
    $h
}

function Invoke-Tune([string]$Model) {
    $csv = Join-Path $OutDir "$Model-tune.csv"
    $script:measured = @{}
    $script:runNo = 1
    foreach ($f in $csv, (Join-Path $OutDir "$Model-context.csv")) {
        if (Test-Path -LiteralPath $f) {
            foreach ($r in Import-Csv -LiteralPath $f) { $script:measured["$f|$($r.config)"] = $r; $script:runNo++ }
        }
    }
    # A run cut off before its CSV row still has a log folder: do not use its number again.
    $last = Get-ChildItem -LiteralPath $logDir -Directory -Filter "$Model-*" -ErrorAction SilentlyContinue |
            ForEach-Object { if ($_.Name -match "^$Model-(\d+)$") { [int]$Matches[1] } } | Measure-Object -Maximum
    $script:runNo = [Math]::Max($script:runNo, [int]$last.Maximum + 1)
    $best = if ($Model -eq 'flint') {
        @{ Ctx = $FlintCtx; CpuMoeLayers = 38; Spec = 'dflash2+ngram'; SpecDraftMax = 3; UBatch = 2048; Threads = 24; CacheType = 'q8_0' }
    } elseif ($Model -eq 'muse') {
        @{ Ctx = $MuseCtx; Spec = 'dflash2'; SpecDraftMax = 15; UBatch = 512; CacheType = 'q8_0' }
    } else {
        @{ Ctx = $LoyalCtx; UBatch = 1024; Spec = 'none'; CacheType = 'q8_0' }
    }
    $bestRes = $null
    $stages = Get-Stages $Model
    foreach ($stage in $stages.Keys) {
        $cands = @(& $stages[$stage] $best)
        if (-not $cands) { continue }
        $results = foreach ($c in $cands) { @{ C = $c; R = (Measure-Config $Model $stage $c $csv) } }
        $win = $results | Sort-Object { Get-Score $_.R } | Select-Object -First 1
        if ((Get-Score $win.R) -eq [double]::MaxValue) {
            Write-Warning "No configuration in stage '$stage' loaded and fit; keeping $(Format-Config $best)."
            continue
        }
        $best = $win.C; $bestRes = $win.R
        Write-Host ("  best {0}: {1} -> step {2} s" -f $stage, (Format-Config $best), $win.R.step_s) -ForegroundColor Green
    }
    if (-not $bestRes) { Write-Warning "Nothing loaded for $Model. See $logDir."; return }
    $best | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutDir "$Model-best.json") -Encoding utf8

    # Context stage: the winner at each size, measured deep into the context.
    $ctxCsv = Join-Path $OutDir "$Model-context.csv"
    $deepBest = $null
    foreach ($ctx in $CtxSizes) {
        $c = $best.Clone(); $c.Ctx = $ctx
        $r = Measure-Config $Model 'context' $c $ctxCsv -Deep
        # Flint: move expert layers to RAM until it fits (the MoE cache adjusts by itself).
        while ($Model -eq 'flint' -and -not $c.MoeCacheFit -and $r.status -ne 'fits' -and $r.status -ne 'bench failed' -and $c.CpuMoeLayers -lt 49) {
            $c = $c.Clone(); $c.CpuMoeLayers += 1
            $r = Measure-Config $Model 'context' $c $ctxCsv -Deep
        }
        # Muse: the draft model is the only part that can give up VRAM without moving layers to the CPU.
        if ($Model -eq 'muse' -and $c.Spec -like 'dflash2*' -and $r.status -ne 'fits' -and $r.status -ne 'bench failed') {
            $c = $c.Clone(); $c.Spec = 'ngram'; $c.Remove('SpecDraftMax')
            $r = Measure-Config $Model 'context' $c $ctxCsv -Deep
        }
        if ($ctx -eq $best.Ctx -and $r.status -eq 'fits') { $deepBest = $c }
    }
    # A full context needs more VRAM than the short tune prompts. Save the configuration
    # that fit with the context 3/4 full, so that long sessions do not run out of memory.
    if ($deepBest -and (Format-Config $deepBest) -ne (Format-Config $best)) {
        Write-Warning "$Model needs $(Format-Config $deepBest) to fit with a full context; saving that."
        $best = $deepBest
        $best | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutDir "$Model-best.json") -Encoding utf8
    }
    Write-Host ''
    Write-Host "$Model fastest at $($best.Ctx) context: .\nvidia\$($launchers[$Model]) $(Format-Config $best)" -ForegroundColor Green
    Write-Host "Context sizes (generation measured with 3/4 of the context filled):"
    Import-Csv -LiteralPath $ctxCsv | Where-Object status -eq 'fits' | Format-Table config, vram_peak_mib, cold_pp_tps, tg_tps -AutoSize | Out-Host
}

# --- Flint extras: settings the tune phase does not try, measured deep into the context ---
function Invoke-FlintExtras {
    $best = Read-Best 'flint'
    if (-not $best) { Write-Warning 'flint has no tuned settings yet (flint-best.json). Run -Phases tune first.'; return }
    $csv = Join-Path $OutDir 'flint-extras.csv'
    $script:measured = @{}
    if (Test-Path -LiteralPath $csv) { foreach ($r in Import-Csv -LiteralPath $csv) { $script:measured["$csv|$($r.config)"] = $r } }
    # Number the runs after the last log folder: a run cut off before its CSV row still has a folder.
    $last = Get-ChildItem -LiteralPath $logDir -Directory -Filter 'flint-*' -ErrorAction SilentlyContinue |
            ForEach-Object { if ($_.Name -match '^flint-(\d+)$') { [int]$Matches[1] } } | Measure-Object -Maximum
    $script:runNo = [int]$last.Maximum + 1
    $start = Format-Config $best
    $bestRes = Measure-Config 'flint' 'extras base' $best $csv -Deep
    if ((Get-Score $bestRes) -eq [double]::MaxValue) { Write-Warning "flint-best.json does not fit deep into the context ($start); stopping."; return }

    $stages = [ordered]@{
        cpu     = { param($b)
            $c = $b.Clone(); $c.Threads = 8; $c.CpuMask = '0x5555'; $c.CpuMaskBatch = '0xFFFFFFFF'; $c.CpuStrict = $true; $c.ThreadsBatch = 24; $c
            $c = $b.Clone(); $c.Threads = 16; $c.CpuMask = '0xFFFF'; $c.CpuMaskBatch = '0xFFFFFFFF'; $c.CpuStrict = $true; $c.ThreadsBatch = 24; $c
            $c = $b.Clone(); $c.Prio = 2; $c }
        vcache  = { param($b)
            foreach ($d in 0, -1) { $c = $b.Clone(); $c.CacheTypeV = 'q4_0'; $c.CpuMoeLayers = $b.CpuMoeLayers + $d; $c } }
        tensors = { param($b)
            # --n-cpu-moe N puts the experts of layers 0..N-1 in RAM: N-1 is the last of them.
            $l = $b.CpuMoeLayers - 1
            foreach ($t in 'up', 'down', '(gate|up)') { $c = $b.Clone(); $c.GpuTensors = "blk\.$l\.ffn_${t}_exps"; $c } }
    }
    foreach ($stage in $stages.Keys) {
        $results = foreach ($c in @(& $stages[$stage] $best)) { @{ C = $c; R = (Measure-Config 'flint' "extras $stage" $c $csv -Deep) } }
        $win = $results | Sort-Object { Get-Score $_.R } | Select-Object -First 1
        # A q4_0 V cache costs some quality at long context: it must win by more than the noise.
        $need = if ($stage -eq 'vcache') { 0.95 } else { 0.98 }
        if ((Get-Score $win.R) -lt $need * (Get-Score $bestRes)) {
            $best = $win.C; $bestRes = $win.R
            Write-Host ("  best extras {0}: {1} -> step {2} s" -f $stage, (Format-Config $best), $bestRes.step_s) -ForegroundColor Green
        } else {
            Write-Host ("  best extras {0}: no change ({1} s)" -f $stage, $bestRes.step_s) -ForegroundColor Green
        }
    }
    if ((Format-Config $best) -ne $start) {
        $best | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutDir 'flint-best.json') -Encoding utf8
        Write-Host "flint-best.json updated: $(Format-Config $best)" -ForegroundColor Green
    } else {
        Write-Host "flint-best.json unchanged: none of the extras was 2% faster." -ForegroundColor Green
    }
}

# --- reasoning eval ---
function Invoke-Eval([string]$Model) {
    $c = if ($Model -eq 'qwen') {
        @{ MoeCacheFit = $true; Spec = 'mtp'; SpecDraftMax = 2; ModelPath = (Join-Path $ModelsDir 'Qwen4-35B-A3B-Unbound-MTPv6-RCO-IQ3_S-00001-of-00002.gguf') }
    } else {
        $b = Read-Best $Model
        if (-not $b) { Write-Warning "$Model has no tuned settings yet ($Model-best.json); using the launcher defaults."; $b = @{} }
        # -1 (no limit) is the launchers' default.
        if ($EvalReasoningBudget -ge 0) { $b.ReasoningBudget = $EvalReasoningBudget }
        $b
    }
    $out = Join-Path $OutDir "reason\$Model"
    $log = Join-Path $logDir "eval-$Model"
    Write-Host "[$Model eval] starting the server: $(Format-Config $c)"
    $w = Start-TestServer $Model $c $log
    if (-not $w) { Write-Warning "[$Model eval] the server did not start: $($script:loadError)"; return }
    try {
        $pyArgs = @('-I', (Join-Path $ws 'evals\reason-eval.py'), '--url', $base, '--model', $Model, '--out', $out,
                    '--suites', $Suites, '--aime-limit', $AimeLimit, '--math-limit', $MathLimit,
                    '--mmlupro-limit', $MmluProLimit, '--max-tokens', $MaxTokens)
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { & $Python @pyArgs 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath "$log.eval.log" -Append | Where-Object { $_ -match ': (ok |BAD)|^\{|^\}|"' } | Out-Host }
        finally { $ErrorActionPreference = $prev }
        if ($LASTEXITCODE -ne 0) { Write-Warning "[$Model eval] reason-eval.py failed; see $log.eval.log. Run again to continue." }
    } finally {
        Stop-TestServer $w
    }
}

function Write-Report {
    $lines = @('# Tuning and reasoning results', '', "Written $(Get-Date -Format 'yyyy-MM-dd HH:mm') by nvidia\tune-models.ps1.", '')
    foreach ($m in 'flint', 'loyal', 'muse') {
        $b = Read-Best $m
        if ($b) { $lines += "- $m tuned settings: ``.\nvidia\$($launchers[$m]) $(Format-Config $b)``" }
    }
    $lines += '', '| model | suite | n | accuracy % | mean tokens | hit limit | loops | empty | unclosed | gen t/s | hours |', '|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|'
    foreach ($m in 'flint', 'loyal', 'muse', 'qwen') {
        $f = Join-Path $OutDir "reason\$m\summary.json"
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $s = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        foreach ($p in $s.PSObject.Properties) {
            $v = $p.Value
            $lines += "| $m | $($p.Name) | $($v.n) | $($v.accuracy_pct) | $($v.mean_tokens) | $($v.hit_limit) | $($v.loops) | $($v.empty_answers) | $($v.unclosed_reasoning) | $($v.gen_tps) | $($v.hours) |"
        }
    }
    $report = Join-Path $OutDir 'report.md'
    $lines | Set-Content -LiteralPath $report -Encoding utf8
    Write-Host ''
    $lines | ForEach-Object { Write-Host $_ }
    Write-Host "Report: $report"
}

if ($Phases -contains 'tune') { foreach ($m in $Models) { if ($m -ne 'qwen') { Invoke-Tune $m } } }
if ($Phases -contains 'extras' -and $Models -contains 'flint') { Invoke-FlintExtras }
if ($Phases -contains 'eval') { foreach ($m in $Models) { Invoke-Eval $m } }
Write-Report

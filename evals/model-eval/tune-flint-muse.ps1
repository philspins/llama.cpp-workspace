# Overnight tuning of the merged Flint file and of Muse with the small drafter. Same idea as nvidia\tune-models.ps1
# (one setting per stage, keep the fastest), but with fixed test texts, repeated rounds and a final between the best.
# Then saves the winners to tune-results\<model>-best.json and starts the router. Run it again to continue.
param([string[]]$Models = @('muse', 'flint'), [switch]$Smoke, [switch]$NoRouter, [int]$Port = 8090)
$ws = Split-Path -Parent (Split-Path -Parent $PSScriptRoot); $nv = Join-Path $ws 'nvidia'; $res = Join-Path $nv 'tune-results'
$dir = Join-Path $res 'tune-flint-muse'; New-Item -ItemType Directory -Force "$dir\logs" | Out-Null   # results, not in git
. "$nv\common.ps1"
$exe = Find-LlamaExe 'llama-server'; $base = "http://127.0.0.1:$Port"
$tag = $(if ($Smoke) { 'smoke' } else { 'rounds' }); $csv = Join-Path $dir "$tag.csv"; $status = Join-Path $dir "$tag-status.txt"
$headroom = 512; $stepPrompt = 2000; $stepGen = 400; $servePrompt = 20000
$launchers = @{ flint = 'launch-flint.ps1'; muse = 'launch-muse.ps1' }
function Say([string]$T) { $l = "$(Get-Date -Format 'MM-dd HH:mm:ss') $T"; Write-Host $l; Add-Content -LiteralPath $status -Value $l -Encoding ascii }
function Get-Vram([string]$F = 'memory.used') { [int](& nvidia-smi.exe "--query-gpu=$F" --format=csv,noheader,nounits | Select-Object -First 1) }
$total = Get-Vram 'memory.total'
if (Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue) { throw 'llama-server is running.' }
$idle = Get-Vram

function Format-Config([hashtable]$C) { ($C.Keys | Sort-Object | ForEach-Object { if ($C[$_] -is [bool]) { "-$_" } elseif ($_ -like '*Path' -or $_ -eq 'DraftModel') { "-$_ $(Split-Path -Leaf $C[$_])" } else { "-$_ $(@($C[$_]) -join ' ')" } }) -join ' ' }
function With([hashtable]$B, [hashtable]$N) { $c = $B.Clone(); foreach ($k in $N.Keys) { if ($null -eq $N[$k]) { $c.Remove($k) } else { $c[$k] = $N[$k] } }; $c }
function Extra([hashtable]$B, [string[]]$A) { $c = $B.Clone(); $c.Extra = @(@($B['Extra']) + $A | Where-Object { $_ }); $c }

$pool = (Get-ChildItem -Path "$ws\llama.cpp\tools\server", "$ws\llama.cpp\common" -Filter *.cpp -File | Sort-Object FullName | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
$asks = [ordered]@{
    summarize = 'Summarize what this code does.', 'Now this part.', 'And this part.'
    edit      = 'Repeat this code exactly, with a one-line comment added above each function. Reply with the code only.', 'Same for this part.', 'Same for this part.'
    write     = 'Based on this code, write a new C++ class with unit tests that parses and validates its command line options.', 'Extend your class so that it also covers this part.', 'Now write a Python version of the most important function in this part.'
    review    = 'Review this code. List the bugs and risks you find and explain each one.', 'Do the same for this part.', 'Compare this part with the first one.'
}
function Invoke-Json([string]$Path, $Body) {
    $b = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 20 -Compress))
    Invoke-RestMethod -Uri "$base$Path" -Method Post -ContentType 'application/json; charset=utf-8' -Body $b -TimeoutSec 1500
}
function Stop-Server($P) {
    if ($P -and -not $P.HasExited) { Stop-Process -Id $P.Id -Force -Confirm:$false -ErrorAction SilentlyContinue; [void]$P.WaitForExit(30000) }
    for ($i = 0; $i -lt 60 -and (Get-Vram) -gt $idle + 300; $i++) { Start-Sleep 1 }
}
function Start-Server([string]$Model, [hashtable]$C, [string]$Log) {
    $a = @(& "$nv\$($launchers[$Model])" @C -Port $Port -ListenHost '127.0.0.1' -PrintArgs) + '--skip-chat-parsing' | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }
    Set-Content -LiteralPath "$Log.args.txt" -Value ($a -join ' ') -Encoding ascii
    $p = Start-Process -FilePath $exe -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput "$Log.out.log" -RedirectStandardError "$Log.err.log"
    $null = $p.Handle; $end = (Get-Date).AddSeconds(300)
    while (-not $p.HasExited -and (Get-Date) -lt $end) {
        Start-Sleep 1
        try { if ((Invoke-WebRequest "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200) { return $p } } catch { }
    }
    Stop-Server $p; $null
}

$script:rows = @(); if (Test-Path -LiteralPath $csv) { $script:rows = @(Import-Csv -LiteralPath $csv) }
$script:n = @(Get-ChildItem -LiteralPath "$dir\logs" -Filter '*.args.txt').Count
# One server start, one row per round. $Fill > 0: a single conversation that fills this many tokens instead.
function Measure-Config([string]$Model, [string]$Stage, [hashtable]$C, [int[]]$Rounds, [int]$Fill = 0) {
    $cfg = Format-Config $C
    $have = { param($r) $script:rows | Where-Object { $_.model -eq $Model -and $_.config -eq $cfg -and $_.round -eq "$r" -and $_.fill -eq "$Fill" } | Select-Object -First 1 }
    $todo = @($Rounds | Where-Object { -not (& $have $_) })
    if ($todo.Count) {
        $script:n++; $log = Join-Path "$dir\logs" ('{0}-{1:D3}' -f $Model, $script:n)
        $smi = Start-Process nvidia-smi.exe -ArgumentList '--query-gpu=memory.used', '--format=csv,noheader,nounits', '-lms', '500' -WindowStyle Hidden -PassThru -RedirectStandardOutput "$log.vram.txt"
        $p = Start-Server $Model $C $log; $new = @()
        foreach ($r in $todo) {
            $o = [ordered]@{ time = ''; model = $Model; stage = $Stage; config = $cfg; round = $r; fill = $Fill; status = 'load failed'; step_s = ''; gen_tps = ''; tps_summarize = ''; tps_edit = ''; tps_write = ''; tps_review = ''; pp_tps = ''; cold_pp_tps = ''; vram_peak = ''; log = (Split-Path -Leaf $log) }
            if ($p) {
                try {
                    if (-not $cpt) { $s = $pool.Substring(0, 40000); $cpt = $s.Length / @((Invoke-Json '/tokenize' @{ content = $s }).tokens).Count }
                    $steps = @(); $gen = @(); $pps = @(); $cold = @(); $k = 0
                    foreach ($t in $(if ($Fill) { @('summarize') } elseif ($Smoke) { @('write') } else { @($asks.Keys) })) {
                        $first = [int]($(if ($Fill) { $Fill } else { $servePrompt }) * $cpt); $part = [int]($stepPrompt * $cpt)
                        $at = ($r * 377000 + $k * 590000) % ($pool.Length - $first - 2 * $part); $k++; $msgs = @(); $tg = @()
                        foreach ($i in 0..$(if ($Fill) { 1 } else { 2 })) {
                            $len = $(if ($i) { $part } else { $first })
                            $msgs += @{ role = 'user'; content = "$($asks[$t][$i])`n`n$($pool.Substring($at, $len))" }; $at += $len
                            $q = @{ messages = $msgs; max_tokens = $stepGen; seed = 100 * $r + $k }; try { $a = Invoke-Json '/v1/chat/completions' $q } catch { Say "  retry: $($_.Exception.Message)"; $q.seed += 1000; $a = Invoke-Json '/v1/chat/completions' $q }
                            $msgs += @{ role = 'assistant'; content = [string]$a.choices[0].message.content }
                            if ($i) { $pps += [double]$a.timings.prompt_per_second } else { $cold += [double]$a.timings.prompt_per_second }
                            if ($a.timings.predicted_n -ge 50) { $tg += 1 / [double]$a.timings.predicted_per_second }
                        }
                        $gen += $tg; if ($tg) { $o["tps_$t"] = [Math]::Round(1 / ($tg | Measure-Object -Average).Average, 1) }
                    }
                    $g = ($gen | Measure-Object -Average).Average; $pp = ($pps | Measure-Object -Average).Average
                    $o.gen_tps = [Math]::Round(1 / $g, 2); $o.pp_tps = [Math]::Round($pp, 0); $o.cold_pp_tps = [Math]::Round(($cold | Measure-Object -Average).Average, 0)
                    $o.step_s = [Math]::Round($stepPrompt / $pp + $stepGen * $g, 3); $o.status = 'ok'
                } catch { $o.status = 'failed'; Say "  $($_.Exception.Message)" }
            }
            $o.time = Get-Date -Format s; $new += [pscustomobject]$o
            if ($p -and $p.HasExited) { $p = $null }
        }
        Stop-Server $p
        if (-not $smi.HasExited) { Stop-Process -Id $smi.Id -Force -Confirm:$false }
        Start-Sleep 1
        $peak = (Get-Content -LiteralPath "$log.vram.txt" | Where-Object { $_ -match '^\s*\d+\s*$' } | ForEach-Object { [int]$_ } | Measure-Object -Maximum).Maximum
        foreach ($o in $new) { $o.vram_peak = $peak; if ($o.status -eq 'ok' -and $peak -gt $total - $headroom) { $o.status = 'too little headroom' }; $o | Export-Csv -LiteralPath $csv -NoTypeInformation -Append }
        $script:rows += $new
    }
    $all = @($Rounds | ForEach-Object { & $have $_ })
    $bad = $(if ($all.Count -lt $Rounds.Count) { [pscustomobject]@{ status = 'no result' } } else { $all }) | Where-Object { $_.status -ne 'ok' } | Select-Object -First 1
    $st = $(if ($bad) { $bad.status } else { 'ok' })
    $r = [pscustomobject]@{ C = $C; Status = $st; Step = $(if ($bad) { [double]::MaxValue } else { ($all | ForEach-Object { [double]$_.step_s } | Measure-Object -Average).Average })
                            Tps = $(if ($bad) { 0 } else { ($all | ForEach-Object { [double]$_.gen_tps } | Measure-Object -Average).Average }); Peak = ($all | ForEach-Object { [int]$_.vram_peak } | Measure-Object -Maximum).Maximum }
    Say ("[{0} {1}] {2}: {3}, step {4:N2} s, {5:N1} t/s, VRAM {6}" -f $Model, $Stage, $cfg, $st, $(if ($bad) { 0 } else { $r.Step }), $r.Tps, $r.Peak)
    $r
}

$start = @{
    flint = @{ ModelPath = (Get-ModelPath 'flint-v1.1-Uncensored-UD-Q4_K_XL.gguf'); LoraScale = 0; Ctx = 131072; CpuMoeLayers = 37; Spec = 'none'; UBatch = 2048; Threads = 16; ThreadsBatch = 24; CpuMask = '0xFFFF'; CpuMaskBatch = '0xFFFFFFFF'; CpuStrict = $true; CacheType = 'q8_0' }
    muse  = @{ Ctx = 131072; Spec = 'dflash2+ngram'; SpecDraftMax = 4; DraftModel = (Get-ModelPath 'Glimmer-1.5-30B-DFlash2-309MiB-stock-IQ2_XXS.gguf'); UBatch = 256; CacheType = 'q8_0' }
}
$before = @{
    flint = @{ Ctx = 131072; CpuMoeLayers = 39; Spec = 'dflash2+ngram'; SpecDraftMax = 2; UBatch = 2048; Threads = 16; ThreadsBatch = 24; CpuMask = '0xFFFF'; CpuMaskBatch = '0xFFFFFFFF'; CpuStrict = $true; CacheType = 'q8_0' }
    muse  = @{ Ctx = 131072; Spec = 'ngram'; UBatch = 512; CacheType = 'q8_0' }
}
$prob = '--spec-draft-sampling', 'probabilistic'
$stages = @{
    flint = [ordered]@{
        # placement, tensors and threads were done overnight. 36 layers leaves too little VRAM with the desktop in use.
        ubatch    = { param($b) $b; foreach ($n in 1024, 3072) { With $b @{ UBatch = $n } } }
        spec      = { param($b) $b; With $b @{ Spec = 'ngram' }
                      $d = With $b @{ CpuMoeLayers = $b.CpuMoeLayers + 2; GpuTensors = $null }
                      foreach ($n in 1, 2, 3) { With $d @{ Spec = 'dflash2'; SpecDraftMax = $n } }
                      With $d @{ Spec = 'dflash2+ngram'; SpecDraftMax = 2 }
                      foreach ($n in 2, 3) { Extra (With $d @{ Spec = 'dflash2'; SpecDraftMax = $n }) $prob } }
    }
    muse = [ordered]@{
        spec     = { param($b) $b; With $b @{ Spec = 'dflash2' }; $before.muse }
        draft    = { param($b) if ($b.Spec -like 'dflash2*') { foreach ($n in 2, 3, 4, 5, 6, 8) { With $b @{ SpecDraftMax = $n } } } }
        sampling = { param($b) if ($b.Spec -like 'dflash2*') { $b; Extra $b $prob; Extra (With $b @{ SpecDraftMax = 8 }) ($prob + @('--spec-draft-p-min', '0.3')); Extra (With $b @{ SpecDraftMax = 8 }) @('--spec-draft-p-min', '0.4') } }
        ngram    = { param($b) if ($b.Spec -like '*ngram') { $b; Extra $b @('--spec-ngram-mod-n-match', '12', '--spec-ngram-mod-n-min', '16', '--spec-ngram-mod-n-max', '32'); Extra $b @('--spec-ngram-mod-n-match', '16', '--spec-ngram-mod-n-min', '32', '--spec-ngram-mod-n-max', '64') } }
        ubatch   = { param($b) if ($b.UBatch -eq 256) { $b; With $b @{ UBatch = 128 }; With $b @{ UBatch = 384 } } }
    }
}
$screen = @{ flint = @(0, 1); muse = @(0, 1, 2) }; $final = @{ flint = @(10, 11, 12); muse = @(10, 11, 12, 13, 14) }; $keep = 4
if ($Smoke) { $screen = @{ flint = @(0); muse = @(0) }; $final = @{ flint = @(10); muse = @(10) }; $keep = 2
    $stages = @{ flint = [ordered]@{ placement = { param($b) $b; With $b @{ CpuMoeLayers = 38 } } }; muse = [ordered]@{ sampling = { param($b) $b; Extra $b $prob } } } }

function Save-Best([string]$Model, [hashtable]$C) {
    $f = $(if ($Smoke) { "$dir\smoke-$Model-best.json" } else { "$res\$Model-best.json" })
    $C | ConvertTo-Json | Set-Content -LiteralPath $f -Encoding utf8
    Say "saved $f : $(Format-Config $C)"
}
function Invoke-Tune([string]$Model) {
    $b = $start[$Model]; $seen = [ordered]@{}
    foreach ($s in $stages[$Model].Keys) {
        $rs = @(& $stages[$Model][$s] $b | ForEach-Object { Measure-Config $Model $s $_ $screen[$Model] })
        foreach ($r in $rs) { $seen[(Format-Config $r.C)] = $r }
        $w = $rs | Where-Object { $_.Status -eq 'ok' } | Sort-Object Step | Select-Object -First 1
        if ($w) { $b = $w.C; Say "  best $s : $(Format-Config $b)" }
    }
    # New texts for the final, so that a lucky screening round does not decide. The old settings run too, for comparison.
    $fin = @($seen.Values | Where-Object { $_.Status -eq 'ok' } | Sort-Object Step | Select-Object -First $keep)
    $fs = @($fin | ForEach-Object { Measure-Config $Model 'final' $_.C $final[$Model] } | Where-Object { $_.Status -eq 'ok' } | Sort-Object Step)
    $null = Measure-Config $Model 'before' $before[$Model] $final[$Model]
    # Within 1% of the fastest is a tie: least VRAM first.
    $order = @($fs | Where-Object { $_.Step -le 1.01 * $fs[0].Step } | Sort-Object Peak) + @($fs | Where-Object { $_.Step -gt 1.01 * $fs[0].Step })
    $win = $null
    foreach ($f in $order) {
        $r = Measure-Config $Model 'full' $f.C @(20) $(if ($Smoke) { 30000 } else { [int](0.9 * $f.C.Ctx) })
        if ($r.Status -eq 'ok') { $win = $f.C; break }
    }
    if (-not $win) { Say "$Model : nothing passed the full-context check, keeping the agreed settings"; return }
    Save-Best $Model $win
    if ($Smoke) { return }
    foreach ($ctx in 65536, 196608, 262144) {
        $c = With $win @{ Ctx = $ctx }; $r = Measure-Config $Model 'context' $c @(20) ([int](0.75 * $ctx))
        while ($Model -eq 'flint' -and $r.Status -ne 'ok' -and $c.CpuMoeLayers -lt 48) { $c = With $c @{ CpuMoeLayers = $c.CpuMoeLayers + 1; GpuTensors = $null }; $r = Measure-Config $Model 'context' $c @(20) ([int](0.75 * $ctx)) }
    }
}

Say "start: $($Models -join ', '), VRAM idle $idle of $total MiB, $exe"
# The agreed settings go in first: they stay if anything below breaks.
if (-not $Smoke) { foreach ($m in $Models) { if (-not ($script:rows | Where-Object { $_.model -eq $m })) { Save-Best $m $start[$m] } } }
foreach ($m in $Models) { $script:cpt = $null; try { Invoke-Tune $m } catch { Say "$m : tuning stopped: $_ $($_.ScriptStackTrace)" } }
# Only this script's test server, never another one.
Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" | Where-Object { $_.CommandLine -match "--port\s+$Port(\s|$)" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -Confirm:$false }
if (-not $Smoke -and -not $NoRouter) {
    if (Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue) { Say 'port 8080 is in use already, router not started' }
    else { $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$nv\serve-models.ps1`"" -WorkingDirectory $ws -WindowStyle Minimized -PassThru; Say "router started, window pid $($p.Id)" }
}
Say 'done'

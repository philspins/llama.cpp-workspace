# Speed test functions. Dot-sourced by the scripts in this folder.
param([string]$Tag = '', [int]$Port = 8090)
$ws = Split-Path -Parent (Split-Path -Parent $PSScriptRoot); $nv = Join-Path $ws 'nvidia'; $res = Join-Path $nv 'tune-results'
$dir = Join-Path $res 'model-eval'; New-Item -ItemType Directory -Force "$dir\logs" | Out-Null   # results, not in git
. "$nv\common.ps1"
$exe = Find-LlamaExe 'llama-server'; $base = "http://127.0.0.1:$Port"
$tag = $(if ($Tag) { $Tag } else { 'rounds' }); $csv = Join-Path $dir "$tag.csv"; $status = Join-Path $dir "$tag-status.txt"
$headroom = 512; $stepPrompt = 2000; $stepGen = 400; $servePrompt = 20000
$launchers = @{ flint = 'launch-flint.ps1'; muse = 'launch-muse.ps1'; qwen4 = 'launch-qwen.ps1'; inkling = 'launch-inkling.ps1'; 'ink-rco' = 'launch-inkling.ps1'; 'ink-ap' = 'launch-inkling.ps1'; defiant = 'launch-defiant.ps1'; dory = 'launch-dory.ps1'; cascade3 = 'launch-nemotron.ps1'; nemochonk = 'launch-nemotron.ps1' }
function Say([string]$T) { $l = "$(Get-Date -Format 'MM-dd HH:mm:ss') $T"; Write-Host $l; foreach ($i in 1..10) { try { Add-Content -LiteralPath $status -Value $l -Encoding ascii -ErrorAction Stop; break } catch { Start-Sleep -Milliseconds 300 } } }   # a program that reads the file can lock it
function Get-Vram([string]$F = 'memory.used') { [int](& nvidia-smi.exe "--query-gpu=$F" --format=csv,noheader,nounits | Select-Object -First 1) }
$total = Get-Vram 'memory.total'
# A router without a loaded model takes no VRAM and may stay up.
if (Get-CimInstance Win32_Process -Filter "Name='llama-server.exe' or Name='llama-bench.exe'" | Where-Object { $_.CommandLine -notlike '*--models-preset*' }) { throw 'llama-server is running.' }
$idle = Get-Vram

function Format-Config([hashtable]$C) { ($C.Keys | Sort-Object | ForEach-Object { if ($C[$_] -is [bool]) { "-$_" } elseif ($_ -like '*Path' -or $_ -eq 'DraftModel') { "-$_ $(Split-Path -Leaf $C[$_])" } else { "-$_ $(@($C[$_]) -join ' ')" } }) -join ' ' }
function With([hashtable]$B, [hashtable]$N) { $c = $B.Clone(); foreach ($k in $N.Keys) { if ($null -eq $N[$k]) { $c.Remove($k) } else { $c[$k] = $N[$k] } }; $c }
function Extra([hashtable]$B, [string[]]$A) { $c = $B.Clone(); $c.Extra = @(@($B['Extra']) + $A | Where-Object { $_ }); $c }

# Fixed text (llama.cpp source from 2026-12-11), so that results stay comparable when llama.cpp is updated.
$pool = [IO.File]::ReadAllText("$ws\evals\sample-text.txt")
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
                    foreach ($t in $(if ($Fill) { @('summarize') } elseif ($false) { @('write') } else { @($asks.Keys) })) {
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

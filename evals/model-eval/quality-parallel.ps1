# The same questions, limits and sampling as quality.ps1 (tools, code, AIME, MMLU-Pro), split over server slots that work at the
# same time. For models that leave VRAM for several slots. The t/s in these results is per slot and shared: measure speed with harness.ps1.
param([string]$Name = 'dory-k2', [string]$Launcher = 'launch-dory.ps1', [string]$Settings = 'Loops=2', [int]$Slots = 8, [int]$PoolCtx = 131072, [int]$Seeds = 2, [int]$Port = 8090)
if ($Launcher -eq 'launch-dory.ps1') { $env:LLAMA_CUDA_BIN = "$PSScriptRoot\..\..\build\dory\bin" }
. "$PSScriptRoot\harness.ps1" -Tag 'quality' -Port $Port
$py = if ($env:EVAL_PYTHON) { $env:EVAL_PYTHON } else { "$ws\evals\work\lmeval-venv\Scripts\python.exe" }; $env:PYTHONIOENCODING = 'utf-8'; $env:PYTHONUNBUFFERED = '1'
$o = "$dir\quality\$Name"; New-Item -ItemType Directory -Force $o | Out-Null
$ct = "`"$ws\evals\code-tool-eval.py`" --url $base --seeds $Seeds"; $re = "`"$ws\evals\reason-eval.py`" --url $base --max-tokens 16384 --aime-limit 10 --mmlupro-limit 56"
$jobs = [ordered]@{
    'tools'  = "$ct --suites tools"
    'aime-0' = "$re --suites aime26 --shard 0/2"; 'aime-1' = "$re --suites aime26 --shard 1/2"
}
foreach ($i in 0..3) { $jobs["code4-$i"] = "$ct --suites code --shard $i/4"; $jobs["mmlu4-$i"] = "$re --suites mmlupro --shard $i/4" }
# One shared cache (-kvu): with a cache per slot, a hybrid model only batches neighbouring slots together.
$cfg = @{ Parallel = $Slots; Ctx = $PoolCtx; Extra = @('-kvu') }
foreach ($kv in $Settings -split ',') { $k, $v = $kv -split '=', 2; $cfg[$k] = $v }
$log = "$dir\logs\qp-$Name"
$a = @(& "$nv\$Launcher" @cfg -Port $Port -ListenHost '127.0.0.1' -PrintArgs) | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }
Set-Content "$log.args.txt" ($a -join ' ')
$p = Start-Process $exe -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log"; $null = $p.Handle
$end = (Get-Date).AddSeconds(300); $ok = $false
while (-not $ok -and -not $p.HasExited -and (Get-Date) -lt $end) { Start-Sleep 1; try { $ok = (Invoke-WebRequest "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { } }
if (-not $ok) { Say "$Name : load failed"; Stop-Server $p; return }
$t0 = Get-Date; Say "$Name : $($jobs.Count) jobs, VRAM $(Get-Vram)"
$run = foreach ($j in $jobs.Keys) { $q = Start-Process $py -ArgumentList "$($jobs[$j]) --out `"$o\$j`"" -WindowStyle Hidden -PassThru -RedirectStandardOutput "$o\$j.log" -RedirectStandardError "$o\$j.err.log"; $null = $q.Handle; $q }
while ($run | Where-Object { -not $_.HasExited }) { if ($p.HasExited) { Say "$Name : server stopped"; $run | Where-Object { -not $_.HasExited } | Stop-Process -Force; break }; Start-Sleep 2 }
Stop-Server $p
Say ("$Name : done in {0:N1} min, exit codes {1}" -f ((Get-Date) - $t0).TotalMinutes, (($run | ForEach-Object { $_.ExitCode }) -join ' '))

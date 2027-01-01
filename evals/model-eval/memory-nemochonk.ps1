# Short check that NemoChonk loads and answers on 32 GB of RAM. Stops the server when less than -MinFreeMiB of RAM is free.
param([int]$Ctx = 32768, [int]$MinFreeMiB = 800, [int]$Limit = 420, [string]$LoadMode = 'auto')
. "$PSScriptRoot\harness.ps1" -Tag 'nemochonk'
$log = "$dir\logs\nemochonk-memory"
$a = @(& "$nv\launch-nemotron.ps1" -Model nemochonk -Ctx $Ctx -LoadMode $LoadMode -ReasoningEffort low -Port $Port -ListenHost '127.0.0.1' -PrintArgs) | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }
Set-Content "$log.args.txt" ($a -join ' ')
function Get-FreeMiB { [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB) }
Say "free RAM before: $(Get-FreeMiB) MiB, VRAM $idle"
$p = Start-Process $exe -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log"; $null = $p.Handle
$t0 = Get-Date; $low = [int]::MaxValue; $ready = $false; $job = $null
try {
    while (((Get-Date) - $t0).TotalSeconds -lt $Limit) {
        Start-Sleep 1; $f = Get-FreeMiB; $low = [Math]::Min($low, $f)
        if ($p.HasExited) { Say "server exited with code $($p.ExitCode)"; break }
        if ($f -lt $MinFreeMiB) { Say "stopped: only $f MiB of RAM free"; break }
        if (-not $ready) {
            try { $ready = (Invoke-WebRequest "$base/health" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { }
            if ($ready) {
                Say ("ready after {0:N0} s, free RAM $f MiB, VRAM $(Get-Vram)" -f ((Get-Date) - $t0).TotalSeconds)
                $job = Start-Job -ArgumentList $base -ScriptBlock { param($u)
                    foreach ($i in 1..3) {
                        $b = @{ messages = @(@{ role = 'user'; content = "Write a Python function that merges overlapping intervals, with tests. Variant $i." }); max_tokens = 400; seed = $i } | ConvertTo-Json -Depth 5
                        $r = Invoke-RestMethod "$u/v1/chat/completions" -Method Post -ContentType 'application/json' -Body $b -TimeoutSec 400
                        "answer $i : $([Math]::Round($r.timings.predicted_per_second, 1)) t/s, $($r.timings.predicted_n) tokens, prompt $([Math]::Round($r.timings.prompt_per_second, 1)) t/s"
                    } }
            }
        } elseif ($job.State -ne 'Running') { break }
    }
    if ($job) { Receive-Job $job -ErrorAction Continue | ForEach-Object { Say $_ }; Say "requests: $($job.State)" }
    if (-not $p.HasExited) { $p.Refresh(); Say "lowest free RAM $low MiB, working set $([int]($p.WorkingSet64 / 1MB)) MiB, private $([int]($p.PrivateMemorySize64 / 1MB)) MiB, VRAM $(Get-Vram)" }
} finally { if ($job) { Stop-Job $job; Remove-Job $job -Force }; Stop-Server $p; Say 'memory check done' }

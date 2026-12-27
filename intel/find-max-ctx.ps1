<#
.SYNOPSIS
  Find the largest -Ctx that launch-qwen.ps1 can serve with given settings, by starting the real
  server at candidate sizes (binary search) and filling each one's context.

.DESCRIPTION
  Stop llama-server first: this needs the GPU and the RAM to itself. It starts .\intel\launch-qwen.ps1
  on -Port (default 8090, so it can't be mistaken for your normal server) with your settings and a
  candidate -Ctx, then:
    1. waits for the model to load (a load failure = too big),
    2. sends one prompt that fills the context almost completely and generates -Gen tokens,
       sampling GPU memory and free system RAM every second,
    3. counts the size as fitting only if both succeed, the peak GPU memory stays under -GpuLimitMiB
       minus -HeadroomMiB, and free RAM never drops below -MinFreeRamMiB.
  The iGPU has no VRAM of its own: its memory is system RAM lent to it (the 'Shared Usage' GPU
  counter), so the context size competes with Windows and every other app. Running out of RAM froze
  this PC before; if free RAM falls below -MinFreeRamMiB the test server is killed and the size is
  recorded as 'low RAM'.
  Sizes are multiples of -Step between -MinCtx and -MaxCtx. Each test takes 2-10 minutes (load, then
  reading the whole prompt at iGPU speed); a search takes about 4 tests. Lower -MaxCtx to save time.

  Results go to intel\bench-results\maxctx-<time>.csv, server logs to the matching -logs folder.

.EXAMPLE
  .\intel\find-max-ctx.ps1                                   # the defaults below
  .\intel\find-max-ctx.ps1 -CpuMoeLayers 2 -UBatch 512 -Threads 8   # settings from .\intel\bench.ps1
  .\intel\find-max-ctx.ps1 -MinCtx 16384 -MaxCtx 131072 -Step 16384
#>
param(
    [ValidateSet('vulkan', 'sycl')][string]$Backend = 'vulkan',
    # Server settings. Run .\intel\bench.ps1 first and pass its winner here.
    [int]$CpuMoeLayers = 0,
    [int]$UBatch = 512,
    [int]$Threads = 0,
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'f16',
    [ValidateSet('both', 'ngram', 'mtp', 'none')][string]$Spec = $(if ($Backend -eq 'vulkan') { 'both' } else { 'none' }),
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'iq4nl',

    # Search range and granularity, in tokens.
    [int]$MinCtx = 16384,
    [int]$MaxCtx = 131072,
    [int]$Step = 8192,
    [int]$GpuLimitMiB = 0,   # 0 = the limit of the -Backend
    [int]$HeadroomMiB = 512,
    [int]$MinFreeRamMiB = 1500,
    [int]$Gen = 64,
    [int]$Port = 8090,
    [int]$LoadTimeoutSec = 900,
    [string]$OutDir = (Join-Path $PSScriptRoot 'bench-results')
)

. "$PSScriptRoot\common.ps1"
if ($GpuLimitMiB -le 0) { $GpuLimitMiB = Get-GpuLimitMiB $Backend }
Add-Type -AssemblyName System.Net.Http

if ($MinCtx % $Step -or $MaxCtx % $Step -or $MinCtx -gt $MaxCtx) { throw '-MinCtx and -MaxCtx must be multiples of -Step, with -MinCtx <= -MaxCtx.' }
if (Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue) {
    throw 'llama-server or llama-bench is running and holds GPU memory and RAM. Stop it first.'
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$csv = Join-Path $OutDir "maxctx-$stamp.csv"
$logDir = Join-Path $OutDir "maxctx-$stamp-logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$launcher = Join-Path $PSScriptRoot 'launch-qwen.ps1'
$base = "http://127.0.0.1:$Port"
$settings = "-Backend $Backend -CpuMoeLayers $CpuMoeLayers -UBatch $UBatch -Threads $Threads -CacheType $CacheType -Spec $Spec -Engram $Engram"

$gpuIdle = Get-GpuMemMiB
$ramTotal = Get-TotalRamMiB
Write-Host "GPU memory: $gpuIdle MiB in use before starting (desktop and other apps). Limit $GpuLimitMiB MiB; RAM $(Get-FreeRamMiB) of $ramTotal MiB free."
Write-Host "Settings: $settings"

$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromHours(2)

# Sends a POST and samples GPU memory and free RAM while it runs. Returns @{ Json; Peak; MinFree; LowRam }.
# If free RAM drops below -MinFreeRamMiB the test server is killed (the PC froze when RAM ran out before).
function Invoke-Post([string]$Path, [string]$Json) {
    $content = New-Object System.Net.Http.StringContent($Json, [Text.Encoding]::UTF8, 'application/json')
    $task = $http.PostAsync("$base$Path", $content)
    $peak = 0; $minFree = [int]::MaxValue; $lowRam = $false
    while (-not $task.IsCompleted) {
        $u = Get-GpuMemMiB
        if ($u -gt $peak) { $peak = $u }
        $f = Get-FreeRamMiB
        if ($f -lt $minFree) { $minFree = $f }
        if ($f -lt $MinFreeRamMiB) { $lowRam = $true; Stop-TestServer $null; break }
        Start-Sleep -Milliseconds 1000
    }
    if ($lowRam) { return @{ Json = ''; Peak = $peak; MinFree = $minFree; LowRam = $true } }
    if ($task.IsFaulted) { throw $task.Exception.InnerException }
    $body = $task.Result.Content.ReadAsStringAsync().Result
    if (-not $task.Result.IsSuccessStatusCode) { throw "HTTP $([int]$task.Result.StatusCode): $body" }
    @{ Json = $body; Peak = $peak; MinFree = $minFree; LowRam = $false }
}

function Stop-TestServer($Wrapper) {
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" |
        Where-Object { $_.CommandLine -match "--port\s+$Port(\s|$)" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($Wrapper -and -not $Wrapper.HasExited) { Stop-Process -Id $Wrapper.Id -Force -ErrorAction SilentlyContinue }
    # Wait until the GPU memory is released.
    for ($i = 0; $i -lt 30 -and (Get-GpuMemMiB) -gt $gpuIdle + 500; $i++) { Start-Sleep -Seconds 1 }
}

# Prompt tokens: this repo's C++ sources, tokenized by the server (once) in chunks.
$script:tokens = $null
function Get-PromptTokens([int]$Count) {
    if (-not $script:tokens -or $script:tokens.Count -lt $Count) {
        $repo = Join-Path (Split-Path -Parent $PSScriptRoot) 'llama.cpp'
        $files = Get-ChildItem -Path (Join-Path $repo 'src'), (Join-Path $repo 'common'), (Join-Path $repo 'tools'), (Join-Path $repo 'ggml\src') -Include *.cpp, *.h -File -Recurse |
                 Sort-Object FullName
        $list = New-Object System.Collections.Generic.List[int]
        foreach ($f in $files) {
            $text = [IO.File]::ReadAllText($f.FullName)
            for ($i = 0; $i -lt $text.Length -and $list.Count -lt $Count; $i += 100000) {
                $chunk = $text.Substring($i, [Math]::Min(100000, $text.Length - $i))
                $r = Invoke-Post '/tokenize' (@{ content = $chunk } | ConvertTo-Json -Compress)
                $list.AddRange([int[]](($r.Json | ConvertFrom-Json).tokens))
            }
            if ($list.Count -ge $Count) { break }
        }
        if ($list.Count -lt $Count) { throw "Only $($list.Count) tokens of source text; need $Count." }
        $script:tokens = $list.ToArray()
    }
    $script:tokens[0..($Count - 1)]
}

function Test-Ctx([int]$Ctx) {
    $row = [ordered]@{ ctx = $Ctx; status = ''; gpu_loaded_mib = ''; gpu_peak_mib = ''; min_free_ram_mib = ''; prompt_tokens = ''
                       prompt_s = ''; pp_tps = ''; tg_tps = ''; settings = $settings }
    $log = Join-Path $logDir "ctx$Ctx"
    Write-Host ("ctx {0,7}: loading..." -f $Ctx) -NoNewline
    $launchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$launcher`"", '-Ctx', $Ctx, '-Port', $Port,
                    '-Backend', $Backend, '-ListenHost', '127.0.0.1', '-Parallel', '1', '-CpuMoeLayers', $CpuMoeLayers, '-UBatch', $UBatch,
                    '-Threads', $Threads, '-CacheType', $CacheType, '-Spec', $Spec, '-Engram', $Engram)
    $wrapper = Start-Process -FilePath 'powershell.exe' -ArgumentList $launchArgs -WindowStyle Hidden -PassThru `
                             -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log"
    try {
        $deadline = (Get-Date).AddSeconds($LoadTimeoutSec)
        $ready = $false
        while (-not $ready -and -not $wrapper.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
            if ((Get-FreeRamMiB) -lt $MinFreeRamMiB) { Stop-TestServer $wrapper; $row.status = 'low RAM'; Write-Host ' LOW RAM while loading: server killed'; return [pscustomobject]$row }
            try { $ready = (Invoke-WebRequest -Uri "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { }
        }
        if (-not $ready) {
            $why = Get-Content "$log.err.log", "$log.out.log" -ErrorAction SilentlyContinue |
                   Select-String -Pattern 'out of memory|failed to|error' | Select-Object -Last 1
            $row.status = if ($wrapper.HasExited) { 'load failed' } else { 'load timed out' }
            Write-Host " $($row.status) $why"
            return [pscustomobject]$row
        }
        $row.gpu_loaded_mib = Get-GpuMemMiB
        Write-Host (" loaded ({0} MiB). Filling the context..." -f $row.gpu_loaded_mib) -NoNewline

        $n = $Ctx - $Gen - 16
        $prompt = Get-PromptTokens $n
        $json = '{"prompt":[' + ($prompt -join ',') + '],"n_predict":' + $Gen + ',"cache_prompt":false,"temperature":0.7}'
        try { $r = Invoke-Post '/completion' $json }
        catch { $row.status = 'request failed'; Write-Host " request failed: $($_.Exception.Message)"; return [pscustomobject]$row }
        $row.gpu_peak_mib = [Math]::Max($r.Peak, $row.gpu_loaded_mib)
        $row.min_free_ram_mib = $r.MinFree
        if ($r.LowRam) { $row.status = 'low RAM'; Write-Host " LOW RAM (free fell to $($r.MinFree) MiB): server killed"; return [pscustomobject]$row }

        $t = ($r.Json | ConvertFrom-Json).timings
        $row.prompt_tokens = $t.prompt_n
        $row.prompt_s = [Math]::Round($t.prompt_ms / 1000, 1)
        $row.pp_tps = [Math]::Round($t.prompt_per_second, 1)
        $row.tg_tps = [Math]::Round($t.predicted_per_second, 2)
        $row.status = if ($row.gpu_peak_mib -le $GpuLimitMiB - $HeadroomMiB) { 'fits' } else { 'too little headroom' }
        Write-Host (" {0}: peak GPU {1} MiB, min free RAM {5} MiB, prompt {2} t/s ({3} s), gen {4} t/s" -f $row.status, $row.gpu_peak_mib, $row.pp_tps, $row.prompt_s, $row.tg_tps, $row.min_free_ram_mib)
        return [pscustomobject]$row
    } finally {
        Stop-TestServer $wrapper
    }
}

# Binary search over the multiples of -Step: memory use only grows with the context size.
$sizes = @(for ($c = $MinCtx; $c -le $MaxCtx; $c += $Step) { $c })
$lo = 0; $hi = $sizes.Count - 1; $best = $null
while ($lo -le $hi) {
    $mid = [int][Math]::Floor(($lo + $hi) / 2)
    $res = Test-Ctx $sizes[$mid]
    $res | Export-Csv -LiteralPath $csv -NoTypeInformation -Append
    if ($res.status -eq 'fits') { $best = $res; $lo = $mid + 1 } else { $hi = $mid - 1 }
}
$http.Dispose()

Write-Host ''
Write-Host "Results: $csv"
if (-not $best) {
    Write-Warning "Not even -Ctx $MinCtx fits with these settings. Try -Spec ngram, raise -CpuMoeLayers or lower -UBatch."
    return
}
$note = if ($best.ctx -eq $MaxCtx) { " (the top of the range: raise -MaxCtx to look further)" } else { '' }
Write-Host ("Largest context that fits: {0}{1}. Peak GPU memory {2} of {3} MiB, lowest free RAM {6} MiB; at that depth prompts read at {4} t/s, generation {5} t/s." -f `
    $best.ctx, $note, $best.gpu_peak_mib, $GpuLimitMiB, $best.pp_tps, $best.tg_tps, $best.min_free_ram_mib)
Write-Host "Launcher arguments: -Ctx $($best.ctx) $settings -Parallel 1"

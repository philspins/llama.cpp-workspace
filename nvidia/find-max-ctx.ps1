<#
.SYNOPSIS
  Find the largest -Ctx that launch-qwen.ps1 can serve with given settings, by starting the real
  server at candidate sizes (binary search) and filling each one's context.

.DESCRIPTION
  Stop llama-server first: this needs the GPU to itself. It starts .\nvidia\launch-qwen.ps1 on
  -Port (default 8090, so it can't be mistaken for your normal server) with your settings and a
  candidate -Ctx, then:
    1. waits for the model to load (a load failure = too big),
    2. sends one prompt that fills the context almost completely and generates -Gen tokens,
       sampling VRAM in use every second,
    3. counts the size as fitting only if both succeed and the peak VRAM leaves -HeadroomMiB free
       for the desktop and other apps.
  Sizes are multiples of -Step between -MinCtx and -MaxCtx. Each test takes 1-5 minutes (load,
  then reading the whole prompt); a search takes about 5 tests.

  VRAM: set "CUDA - Sysmem Fallback Policy" to "Prefer No Sysmem Fallback" for llama-server.exe in
  NVIDIA Control Panel first. Otherwise the driver can spill into system RAM instead of failing, and
  the peak VRAM reading tops out near the total: that is counted as not fitting, but the fill takes
  much longer.

  Results go to nvidia\bench-results\maxctx-<time>.csv, server logs to the matching -logs folder.

.EXAMPLE
  .\nvidia\find-max-ctx.ps1                                   # the sweep's winner (defaults below)
  .\nvidia\find-max-ctx.ps1 -CpuMoeLayers 24                  # what fits with 2 more layers on the GPU
  .\nvidia\find-max-ctx.ps1 -MinCtx 65536 -MaxCtx 196608 -Step 16384
#>
param(
    # Server settings. Defaults: bench.ps1's fastest settings (sweep 2026-12-17) and the desktop shortcut.
    [int]$CpuMoeLayers = 26,
    [int]$UBatch = 2048,
    [int]$Threads = 24,
    [ValidateSet('q8_0', 'f16')][string]$CacheType = 'q8_0',
    [ValidateSet('iq4nl', 'q8')][string]$Engram = 'q8',
    [ValidateSet('none', 'q8', 'bf16')][string]$Vision = 'q8',

    # Search range and granularity, in tokens.
    [int]$MinCtx = 32768,
    [int]$MaxCtx = 262144,
    [int]$Step = 8192,
    [int]$HeadroomMiB = 512,
    [int]$Gen = 64,
    [int]$Port = 8090,
    [int]$LoadTimeoutSec = 600,
    [string]$OutDir = (Join-Path $PSScriptRoot 'bench-results')
)

. "$PSScriptRoot\common.ps1"
Add-Type -AssemblyName System.Net.Http

if ($MinCtx % $Step -or $MaxCtx % $Step -or $MinCtx -gt $MaxCtx) { throw '-MinCtx and -MaxCtx must be multiples of -Step, with -MinCtx <= -MaxCtx.' }
if (Get-Process llama-server, llama-bench -ErrorAction SilentlyContinue) {
    throw 'llama-server or llama-bench is running and holds GPU memory. Stop it first.'
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$csv = Join-Path $OutDir "maxctx-$stamp.csv"
$logDir = Join-Path $OutDir "maxctx-$stamp-logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$launcher = Join-Path $PSScriptRoot 'launch-qwen.ps1'
$base = "http://127.0.0.1:$Port"
$settings = "-CpuMoeLayers $CpuMoeLayers -UBatch $UBatch -Threads $Threads -CacheType $CacheType -Engram $Engram -Vision $Vision"

function Get-VramUsedMiB {
    $v = & nvidia-smi.exe --query-gpu=memory.used --format=csv,noheader,nounits 2>$null | Select-Object -First 1
    if ($v) { [int]$v } else { 0 }
}
$vramTotal = [int](& nvidia-smi.exe --query-gpu=memory.total --format=csv,noheader,nounits | Select-Object -First 1)
$vramIdle = Get-VramUsedMiB
Write-Host "VRAM: $vramIdle of $vramTotal MiB in use before starting (desktop and other apps)."
Write-Host "Settings: $settings"

$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromHours(2)

# Sends a POST and samples VRAM while it runs. Returns @{ Json; Peak }.
function Invoke-Post([string]$Path, [string]$Json) {
    $content = New-Object System.Net.Http.StringContent($Json, [Text.Encoding]::UTF8, 'application/json')
    $task = $http.PostAsync("$base$Path", $content)
    $peak = 0
    while (-not $task.IsCompleted) {
        $u = Get-VramUsedMiB
        if ($u -gt $peak) { $peak = $u }
        Start-Sleep -Milliseconds 1000
    }
    if ($task.IsFaulted) { throw $task.Exception.InnerException }
    $body = $task.Result.Content.ReadAsStringAsync().Result
    if (-not $task.Result.IsSuccessStatusCode) { throw "HTTP $([int]$task.Result.StatusCode): $body" }
    @{ Json = $body; Peak = $peak }
}

function Stop-TestServer($Wrapper) {
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" |
        Where-Object { $_.CommandLine -match "--port\s+$Port(\s|$)" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($Wrapper -and -not $Wrapper.HasExited) { Stop-Process -Id $Wrapper.Id -Force -ErrorAction SilentlyContinue }
    # Wait until the GPU memory is released.
    for ($i = 0; $i -lt 30 -and (Get-VramUsedMiB) -gt $vramIdle + 300; $i++) { Start-Sleep -Seconds 1 }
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
    $row = [ordered]@{ ctx = $Ctx; status = ''; vram_loaded_mib = ''; vram_peak_mib = ''; prompt_tokens = ''
                       prompt_s = ''; pp_tps = ''; tg_tps = ''; settings = $settings }
    $log = Join-Path $logDir "ctx$Ctx"
    Write-Host ("ctx {0,7}: loading..." -f $Ctx) -NoNewline
    $launchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$launcher`"", '-Ctx', $Ctx, '-Port', $Port,
                    '-ListenHost', '127.0.0.1', '-Parallel', '1', '-CpuMoeLayers', $CpuMoeLayers, '-UBatch', $UBatch,
                    '-Threads', $Threads, '-CacheType', $CacheType, '-Engram', $Engram, '-Vision', $Vision)
    $wrapper = Start-Process -FilePath 'powershell.exe' -ArgumentList $launchArgs -WindowStyle Hidden -PassThru `
                             -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log"
    try {
        $deadline = (Get-Date).AddSeconds($LoadTimeoutSec)
        $ready = $false
        while (-not $ready -and -not $wrapper.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
            try { $ready = (Invoke-WebRequest -Uri "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { }
        }
        if (-not $ready) {
            $why = Get-Content "$log.err.log", "$log.out.log" -ErrorAction SilentlyContinue |
                   Select-String -Pattern 'out of memory|failed to|error' | Select-Object -Last 1
            $row.status = if ($wrapper.HasExited) { 'load failed' } else { 'load timed out' }
            Write-Host " $($row.status) $why"
            return [pscustomobject]$row
        }
        $row.vram_loaded_mib = Get-VramUsedMiB
        Write-Host (" loaded ({0} MiB). Filling the context..." -f $row.vram_loaded_mib) -NoNewline

        $n = $Ctx - $Gen - 16
        $prompt = Get-PromptTokens $n
        $json = '{"prompt":[' + ($prompt -join ',') + '],"n_predict":' + $Gen + ',"cache_prompt":false,"temperature":0.7}'
        try { $r = Invoke-Post '/completion' $json }
        catch { $row.status = 'request failed'; Write-Host " request failed: $($_.Exception.Message)"; return [pscustomobject]$row }

        $t = ($r.Json | ConvertFrom-Json).timings
        $row.vram_peak_mib = [Math]::Max($r.Peak, $row.vram_loaded_mib)
        $row.prompt_tokens = $t.prompt_n
        $row.prompt_s = [Math]::Round($t.prompt_ms / 1000, 1)
        $row.pp_tps = [Math]::Round($t.prompt_per_second, 1)
        $row.tg_tps = [Math]::Round($t.predicted_per_second, 2)
        $row.status = if ($row.vram_peak_mib -le $vramTotal - $HeadroomMiB) { 'fits' } else { 'too little headroom' }
        Write-Host (" {0}: peak {1} MiB, prompt {2} t/s ({3} s), gen {4} t/s" -f $row.status, $row.vram_peak_mib, $row.pp_tps, $row.prompt_s, $row.tg_tps)
        return [pscustomobject]$row
    } finally {
        Stop-TestServer $wrapper
    }
}

# Binary search over the multiples of -Step: VRAM use only grows with the context size.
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
    Write-Warning "Not even -Ctx $MinCtx fits with these settings. Raise -CpuMoeLayers or lower -UBatch."
    return
}
$note = if ($best.ctx -eq $MaxCtx) { " (the top of the range: raise -MaxCtx to look further)" } else { '' }
Write-Host ("Largest context that fits: {0}{1}. Peak VRAM {2} of {3} MiB; at that depth prompts read at {4} t/s, generation {5} t/s." -f `
    $best.ctx, $note, $best.vram_peak_mib, $vramTotal, $best.pp_tps, $best.tg_tps)
Write-Host "Launcher arguments: -Ctx $($best.ctx) $settings -Parallel 1"

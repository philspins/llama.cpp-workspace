<#
.SYNOPSIS
  Check the build from build-loyal.ps1 (build\patched\bin) before relying on it: does Loyal answer
  sensibly, and is Qwen4 as fast on it as on the release build in nvidia\bin?

.DESCRIPTION
  Stop llama-server first. Runs on -Port (default 8093), in three steps:
    1. Loyal: starts launch-loyal.ps1 and asks three short questions with known answers. Wrong or
       garbled answers mean the patch did not carry over to this release (the weight rotation is off).
    2. Loyal image input: draws a picture with a number on it and asks for the number. Informational:
       Loyal's vision projector is the stock Qwen3.8-27B one and may simply not work well.
    3. Speed: starts launch-qwen.ps1 (defaults, -QwenCtx context) once on nvidia\bin and once on
       build\patched\bin and measures both with bench.ps1 -Mode server. They should be within a few
       percent; the patch does not touch the code Qwen4 runs.
  When Loyal answers all three and Qwen4 is no more than 5% slower, it writes build\patched\bin\CHECKED.txt
  and from then on every launcher (and serve-models.ps1, now with Loyal) uses the patched build.
  Takes about 10-15 minutes. Logs and numbers go to nvidia\tune-results\check-patched\.

.EXAMPLE
  .\nvidia\check-patched.ps1
  .\nvidia\check-patched.ps1 -SkipSpeed
#>
param(
    [int]$Port = 8093,
    [int]$QwenCtx = 32768,
    [int]$ServerPrompt = 12000,
    [switch]$SkipLoyal,
    [switch]$SkipSpeed,
    [int]$LoadTimeoutSec = 600,
    [string]$OutDir = (Join-Path $PSScriptRoot 'tune-results\check-patched')
)

. "$PSScriptRoot\common.ps1"

$patchedExe = Join-Path $PatchedDir 'llama-server.exe'
if (-not (Test-Path -LiteralPath $patchedExe)) { throw "No $patchedExe yet. Run .\nvidia\build-loyal.ps1 first." }
if (-not (Test-LoyalBuild $patchedExe)) { throw "$patchedExe has no Loyal patch (VERSION.txt). Run .\nvidia\build-loyal.ps1 again." }
if (Get-Process llama-server -ErrorAction SilentlyContinue) { throw 'llama-server is running and holds GPU memory. Stop it first.' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$base = "http://127.0.0.1:$Port"
Write-Host "Patched build: $((Get-Content -LiteralPath (Join-Path $PatchedDir 'VERSION.txt') -Raw).Trim())"

function Stop-CheckServer($Wrapper) {
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" |
        Where-Object { $_.CommandLine -match "--port\s+$Port(\s|$)" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($Wrapper -and -not $Wrapper.HasExited) { Stop-Process -Id $Wrapper.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
}

# Starts a launcher on -Port and waits until it answers. Returns the wrapper process, or throws.
function Start-CheckServer([string]$Launcher, [string[]]$LauncherArgs, [string]$Log) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot $Launcher)`"",
                 '-Port', $Port, '-ListenHost', '127.0.0.1') + $LauncherArgs
    $w = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -PassThru `
                       -RedirectStandardOutput "$Log.out.log" -RedirectStandardError "$Log.err.log"
    $deadline = (Get-Date).AddSeconds($LoadTimeoutSec)
    while (-not $w.HasExited -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        try { if ((Invoke-WebRequest -Uri "$base/health" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200) { return $w } } catch { }
    }
    Stop-CheckServer $w
    $why = Get-Content "$Log.err.log", "$Log.out.log" -ErrorAction SilentlyContinue | Select-String 'error|failed|Missing|unsupported' | Select-Object -Last 3
    throw "$Launcher did not start. $($why -join ' | ') (logs: $Log.*.log)"
}

# One chat request. Returns the answer text, the reasoning length and the generation speed.
function Invoke-Chat($Content, [int]$MaxTokens = 4096) {
    $body = @{ messages = @(@{ role = 'user'; content = $Content }); max_tokens = $MaxTokens } | ConvertTo-Json -Depth 8
    $r = Invoke-RestMethod -Uri "$base/v1/chat/completions" -Method Post -ContentType 'application/json' `
                           -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 900
    $m = $r.choices[0].message
    [pscustomobject]@{
        Answer    = "$($m.content)".Trim()
        Reasoning = "$($m.reasoning_content)".Length
        Tokens    = $r.usage.completion_tokens
        GenTps    = if ($r.PSObject.Properties['timings']) { [Math]::Round($r.timings.predicted_per_second, 1) } else { '' }
    }
}

$results = @()
$loyalOk = $false
$speedOk = $false

# --- 1 and 2: Loyal ---
if (-not $SkipLoyal) {
    $env:LLAMA_CUDA_BIN = $null
    $hasVision = Test-Path -LiteralPath (Join-Path $ModelsDir 'mmproj-F16.gguf')
    $loyalArgs = @('-Ctx', '16384') + $(if (-not $hasVision) { @('-Vision', 'none') })
    Write-Host "`n[1] Loyal: starting ..."
    $w = Start-CheckServer 'launch-loyal.ps1' $loyalArgs (Join-Path $OutDir 'loyal')
    try {
        $questions = @(
            @{ Q = 'What is 17 * 23? Reply with the number only.'; A = '391' },
            @{ Q = 'What is the capital of Australia? Reply with one word.'; A = 'Canberra' },
            @{ Q = 'What is the chemical symbol for gold? Reply with the symbol only.'; A = 'Au' }
        )
        $ok = 0
        foreach ($q in $questions) {
            $a = Invoke-Chat $q.Q
            $pass = $a.Answer -match [regex]::Escape($q.A)
            if ($pass) { $ok++ }
            Write-Host ("  {0} {1} -> '{2}' (thinking {3} chars, {4} tokens, {5} t/s)" -f $(if ($pass) { 'ok ' } else { 'BAD' }), $q.Q, ($a.Answer -replace '\s+', ' ').Substring(0, [Math]::Min(80, $a.Answer.Length)), $a.Reasoning, $a.Tokens, $a.GenTps)
            $results += [pscustomobject]@{ check = 'loyal'; item = $q.Q; result = $(if ($pass) { 'ok' } else { 'wrong' }); answer = $a.Answer; gen_tps = $a.GenTps }
        }
        $loyalOk = $ok -eq $questions.Count
        if ($loyalOk) { Write-Host '  Loyal answers correctly: the patch works on this release.' -ForegroundColor Green }
        else { Write-Warning "Loyal got $ok of $($questions.Count) right. Garbled answers mean the patch did not carry over; see $OutDir\loyal.*.log." }

        if ($hasVision) {
            Write-Host "`n[2] Loyal image input ..."
            Add-Type -AssemblyName System.Drawing
            $bmp = New-Object Drawing.Bitmap 448, 224
            $g = [Drawing.Graphics]::FromImage($bmp)
            $g.Clear([Drawing.Color]::White)
            $g.DrawString('7351', (New-Object Drawing.Font 'Arial', 72, ([Drawing.FontStyle]::Bold)), [Drawing.Brushes]::Black, 40, 50)
            $ms = New-Object IO.MemoryStream
            $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
            $g.Dispose(); $bmp.Dispose()
            $png = [Convert]::ToBase64String($ms.ToArray())
            $content = @(@{ type = 'text'; text = 'What number is written in this image? Reply with the number only.' },
                         @{ type = 'image_url'; image_url = @{ url = "data:image/png;base64,$png" } })
            try {
                $a = Invoke-Chat $content
                $pass = $a.Answer -match '7351'
                Write-Host ("  {0} image of '7351' -> '{1}'" -f $(if ($pass) { 'ok ' } else { 'BAD' }), ($a.Answer -replace '\s+', ' '))
                $results += [pscustomobject]@{ check = 'loyal-vision'; item = 'read 7351'; result = $(if ($pass) { 'ok' } else { 'wrong' }); answer = $a.Answer; gen_tps = $a.GenTps }
                if (-not $pass) { Write-Warning 'Loyal did not read the image. Its vision projector may not suit it; use launch-loyal.ps1 -Vision none.' }
            } catch {
                Write-Warning "The image request failed: $($_.Exception.Message)"
                $results += [pscustomobject]@{ check = 'loyal-vision'; item = 'read 7351'; result = 'failed'; answer = "$($_.Exception.Message)"; gen_tps = '' }
            }
        } else { Write-Host "`n[2] skipped: no Loyal vision projector (.\scripts\download-models.ps1 -Only loyal-mmproj)." }
    } finally { Stop-CheckServer $w }
}

# --- 3: Qwen4 speed, release build against patched build ---
if (-not $SkipSpeed) {
    $speed = @{}
    foreach ($b in @(@{ Name = 'release'; Dir = $PrebuiltDir }, @{ Name = 'patched'; Dir = $PatchedDir })) {
        Write-Host "`n[3] Qwen4 on the $($b.Name) build ($($b.Dir)) ..."
        $env:LLAMA_CUDA_BIN = $b.Dir
        try {
            $w = Start-CheckServer 'launch-qwen.ps1' @('-Ctx', $QwenCtx) (Join-Path $OutDir "qwen-$($b.Name)")
            try {
                $prev = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'bench.ps1') -Mode server -Server $base `
                        -OutDir $OutDir -Label "qwen-$($b.Name)" -ServerPrompt $ServerPrompt 2>&1 |
                        ForEach-Object { "$_" } | Out-File -LiteralPath (Join-Path $OutDir "qwen-$($b.Name).bench.log") -Encoding utf8
                } finally { $ErrorActionPreference = $prev }
            } finally { Stop-CheckServer $w }
        } finally { $env:LLAMA_CUDA_BIN = $null }
        $rows = @(Import-Csv -LiteralPath (Join-Path $OutDir 'server.csv') -ErrorAction SilentlyContinue | Where-Object label -eq "qwen-$($b.Name)")
        $cold = $rows | Where-Object request -eq 'cold' | Select-Object -Last 1
        $fu = $rows | Where-Object request -eq 'follow-up' | Select-Object -Last 1
        if (-not $cold -or -not $fu) { Write-Warning "No measurements for the $($b.Name) build; see $OutDir\qwen-$($b.Name).bench.log."; continue }
        $speed[$b.Name] = @{ pp = [double]$cold.prompt_tps; tg = [double]$fu.gen_tps }
        Write-Host ("  prompt {0} t/s, generation {1} t/s" -f $cold.prompt_tps, $fu.gen_tps)
    }
    if ($speed.release -and $speed.patched) {
        $speedOk = $true
        foreach ($k in 'pp', 'tg') {
            $pct = [Math]::Round(100 * ($speed.patched[$k] / $speed.release[$k] - 1), 1)
            $label = @{ pp = 'prompt'; tg = 'generation' }[$k]
            $results += [pscustomobject]@{ check = 'qwen-speed'; item = $label; result = "$pct%"; answer = "release $($speed.release[$k]), patched $($speed.patched[$k])"; gen_tps = '' }
            if ($pct -lt -5) { $speedOk = $false; Write-Warning "Qwen4 $label speed is $pct% on the patched build. Set `$env:LLAMA_CUDA_BIN = '$PrebuiltDir' to keep the release build for the other models." }
            else { Write-Host "  Qwen4 $label on the patched build: $pct% against the release build." -ForegroundColor Green }
        }
    }
}

$results | Export-Csv -LiteralPath (Join-Path $OutDir 'results.csv') -NoTypeInformation
$marker = Join-Path $PatchedDir 'CHECKED.txt'
if ($loyalOk -and $speedOk) {
    Set-Content -LiteralPath $marker -Encoding ascii -Value "Passed check-patched.ps1 on $(Get-Date -Format s)"
    Write-Host 'Passed. Every launcher now uses the patched build, and serve-models.ps1 includes Loyal.' -ForegroundColor Green
} elseif ($SkipLoyal -or $SkipSpeed) {
    Write-Host 'Some checks were skipped, so the other launchers stay on nvidia\bin. Run without -Skip* to switch them.'
} else {
    Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue
    Write-Warning 'Not passed: the other launchers stay on nvidia\bin. launch-loyal.ps1 still uses the patched build.'
}
Write-Host "`nResults: $(Join-Path $OutDir 'results.csv')"

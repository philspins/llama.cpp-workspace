<#
.SYNOPSIS
  Show live progress of model downloads started by download-models.ps1: percent, GiB, speed and ETA.
  Run it in a second PowerShell window while the download runs. Ctrl+C to stop watching (the
  download itself is not affected).

.PARAMETER Only
  Model tags to watch (as in download-models.ps1). Default: every known file that is partly
  downloaded, i.e. present but smaller than its full size.

.PARAMETER Interval
  Seconds between updates. Default 2.

.EXAMPLE
  .\intel\watch-download.ps1
  .\intel\watch-download.ps1 -Only engram-q8
#>
param(
    [ValidateSet('all', 'big', 'small', 'uncensored', 'engram-q8')][string[]]$Only = @(),
    [int]$Interval = 2
)

. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\models.ps1"

# Files to watch: name, full path, expected size.
$watch = foreach ($m in $Models) {
    if ($Only.Count -and $Only -notcontains 'all' -and $Only -notcontains $m.Tag) { continue }
    foreach ($file in $m.Files) {
        $leaf = Split-Path $file.Path -Leaf
        [pscustomobject]@{ Tag = $m.Tag; Name = $leaf; Path = (Join-Path $ModelsDir $leaf); Size = [double]$file.Size }
    }
}
if (-not $Only.Count) {
    # default: only files that have started but not finished
    $watch = @($watch | Where-Object { (Test-Path -LiteralPath $_.Path) -and (Get-Item -LiteralPath $_.Path).Length -lt $_.Size })
    if (-not $watch.Count) { Write-Host "No partial downloads in $ModelsDir. Start one with .\intel\download-models.ps1, or pass -Only <tag>."; return }
}

function Get-Have($p) { if (Test-Path -LiteralPath $p) { [double](Get-Item -LiteralPath $p).Length } else { 0.0 } }
function Format-Span([double]$sec) {
    if ($sec -lt 0 -or [double]::IsInfinity($sec) -or [double]::IsNaN($sec)) { return '--:--:--' }
    $t = [timespan]::FromSeconds([math]::Round($sec)); '{0:00}:{1:00}:{2:00}' -f [int][math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds
}

# speed = average over the last ~30 s, so it is steady but still reacts to changes
$history = @{}
foreach ($w in $watch) { $history[$w.Path] = New-Object System.Collections.Generic.Queue[object] }
$window = [math]::Max(2, [int](30 / $Interval))

while ($true) {
    $now = Get-Date
    $lines = @("Downloads in $ModelsDir   ($($now.ToString('HH:mm:ss')), Ctrl+C to stop watching)", '')
    $allDone = $true
    foreach ($w in $watch) {
        $have = Get-Have $w.Path
        $q = $history[$w.Path]
        $q.Enqueue(@($now, $have)); while ($q.Count -gt $window) { [void]$q.Dequeue() }
        $first = $q.Peek()
        $dt = ($now - $first[0]).TotalSeconds
        $rate = if ($dt -gt 0) { ($have - $first[1]) / $dt } else { 0 }
        $pct = if ($w.Size -gt 0) { [math]::Min(100, 100 * $have / $w.Size) } else { 0 }
        $bar = ('#' * [int]($pct / 4)).PadRight(25, '.')

        if ($have -ge $w.Size) { $state = 'done' }
        elseif ($have -eq 0) { $state = 'not started'; $allDone = $false }
        elseif ($rate -le 0 -and $q.Count -ge $window) { $state = 'stalled / not running'; $allDone = $false }
        else { $state = '{0,6:N1} MB/s  ETA {1}' -f ($rate / 1MB), (Format-Span (($w.Size - $have) / $rate)); $allDone = $false }

        $lines += $w.Name
        $lines += '  [{0}] {1,5:N1}%  {2,6:N2} / {3:N2} GiB  {4}' -f $bar, $pct, ($have / 1GB), ($w.Size / 1GB), $state
    }
    Clear-Host
    $lines | ForEach-Object { Write-Host $_ }
    if ($allDone) { Write-Host ''; Write-Host 'All watched files are complete.'; break }
    Start-Sleep -Seconds $Interval
}

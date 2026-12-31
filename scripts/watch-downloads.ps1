<#
.SYNOPSIS
  Show live progress of every download into the models folder (default C:\models): percent, GiB,
  speed and ETA. Run it in a second PowerShell window. Ctrl+C stops watching; the downloads go on.

.DESCRIPTION
  It looks at every file under the folder, subfolders included, and shows:
    - files that grew in the last -IdleSeconds (any program: download-models.ps1, a browser, a
      Hugging Face hub cache such as hub\models--<org>--<name>\blobs\...),
    - partial files that stopped growing: catalogue files smaller than their full size, and files
      with a partial-download extension (.incomplete, .part, .partial, .download, .crdownload).
  The full size, for percent and ETA, comes from scripts\models.ps1 for the files download-models.ps1
  fetches, and from the Hugging Face API for blobs in a hub cache (looked up once per repo). Other
  files show their size and speed only.

.PARAMETER UntilDone
  Exit once no download is left (after at least one was seen). Default: keep watching for new ones.

.EXAMPLE
  .\scripts\watch-downloads.ps1
  .\scripts\watch-downloads.ps1 -UntilDone
  .\scripts\watch-downloads.ps1 -Path D:\models -Interval 5
#>
param(
    [string]$Path = '',
    # Seconds between updates.
    [int]$Interval = 2,
    # A file that has not grown for this long is no longer shown, unless it is known to be partial.
    [int]$IdleSeconds = 60,
    [switch]$UntilDone
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\models.ps1"
$root = if ($Path) { $Path } else { $ModelsDir }
if (-not (Test-Path -LiteralPath $root)) { throw "$root does not exist." }
$root = (Resolve-Path -LiteralPath $root).Path.TrimEnd('\')

# Catalogue: leaf name -> full size and a label.
$known = @{}
foreach ($m in $Models) {
    foreach ($f in $m.Files) { $leaf = if ($f.As) { $f.As } else { Split-Path $f.Path -Leaf }; $known[$leaf] = @{ Size = [double]$f.Size; Label = "[$($m.Tags[0])] $leaf" } }
}
$partialExt = '\.(incomplete|part|partial|download|crdownload)$'

# Hugging Face hub cache: <type>s--<org>--<name>\blobs\[lfs-sha256-]<sha256>. The API lists each
# file's LFS sha256 and size, so the blob name gives the file it belongs to.
$hubRepos = @{}
function Resolve-HubBlob([string]$FullPath) {
    if ($FullPath -notmatch '\\(models|datasets|spaces)--([^\\]+)\\blobs\\(?:lfs-sha256-)?([0-9a-f]{64})') { return $null }
    $kind = $Matches[1]; $repo = $Matches[2] -replace '--', '/'; $oid = $Matches[3]
    $key = "$kind/$repo"
    if (-not $hubRepos.ContainsKey($key)) {
        $map = @{}
        try {
            $entries = Invoke-RestMethod -Uri "https://huggingface.co/api/$kind/$repo/tree/main?recursive=true" -TimeoutSec 20
            foreach ($e in $entries) { if ($e.lfs) { $map[$e.lfs.oid] = @{ Size = [double]$e.size; Label = "$repo/$($e.path)" } } }
        } catch { }   # private, gated or offline: size stays unknown
        $hubRepos[$key] = $map
    }
    $hubRepos[$key][$oid]
}

function Format-Span([double]$Sec) {
    if ($Sec -lt 0 -or [double]::IsInfinity($Sec) -or [double]::IsNaN($Sec)) { return '--:--:--' }
    $t = [timespan]::FromSeconds([math]::Round($Sec)); '{0:00}:{1:00}:{2:00}' -f [int][math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds
}

# Per file: size history (speed = average over the last ~30 s), when it last grew, its full size and label.
$state = @{}
$window = [math]::Max(2, [int](30 / $Interval))
$seenAny = $false
$first = $true

while ($true) {
    $now = Get-Date
    $files = @(Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction SilentlyContinue)
    $present = @{}
    foreach ($f in $files) {
        $p = $f.FullName; $size = [double]$f.Length; $present[$p] = $true
        $s = $state[$p]
        if (-not $s) {
            $s = @{ Hist = New-Object System.Collections.Generic.Queue[object]; LastGrow = $null; Info = $null; Looked = $false }
            $state[$p] = $s
            $k = $known[$f.Name]
            if ($k) { $s.Info = $k; $s.Looked = $true }
        } elseif ($size -ne $s.Hist.ToArray()[-1][1]) {
            $s.LastGrow = $now
        }
        $s.Hist.Enqueue(@($now, $size)); while ($s.Hist.Count -gt $window) { [void]$s.Hist.Dequeue() }
        $s.Size = $size
        $s.Name = $p.Substring($root.Length + 1)
        $s.PartialName = $f.Name -match $partialExt
    }
    foreach ($p in @($state.Keys)) { if (-not $present[$p]) { $state.Remove($p) } }   # renamed or deleted

    $rows = foreach ($p in $state.Keys) {
        $s = $state[$p]
        $growing = $s.LastGrow -and ($now - $s.LastGrow).TotalSeconds -le $IdleSeconds
        if (($growing -or $s.PartialName) -and -not $s.Looked) { $s.Info = Resolve-HubBlob $p; $s.Looked = $true }
        $full = if ($s.Info) { $s.Info.Size } else { 0 }
        $partial = $s.PartialName -or ($full -gt 0 -and $s.Size -lt $full)
        if (-not ($growing -or $partial)) { continue }
        # A catalogue file that is complete and not growing is not a download.
        if (-not $growing -and $full -gt 0 -and $s.Size -ge $full) { continue }
        $h = $s.Hist.ToArray()
        $dt = ($h[-1][0] - $h[0][0]).TotalSeconds
        $rate = if ($dt -gt 0) { ($h[-1][1] - $h[0][1]) / $dt } else { 0 }
        [pscustomobject]@{ Label = if ($s.Info) { $s.Info.Label } else { $s.Name }; Size = $s.Size; Full = $full
                           Rate = $rate; Growing = $growing; Done = $full -gt 0 -and $s.Size -ge $full }
    }
    $rows = @($rows | Sort-Object Label)

    $lines = @("Downloads in $root   ($($now.ToString('HH:mm:ss')), Ctrl+C to stop watching)", '')
    if ($first) {
        $lines += 'Looking for files that grow...'
    } elseif (-not $rows.Count) {
        $lines += 'No downloads in progress. Watching for new ones.'
    }
    foreach ($r in $rows) {
        if ($r.Done) { $status = 'done' }
        elseif ($first) { $status = 'measuring...' }
        elseif (-not $r.Growing -or $r.Rate -le 0) { $status = 'stalled / not running' }
        elseif ($r.Full -gt 0) { $status = '{0,6:N1} MB/s  ETA {1}' -f ($r.Rate / 1MB), (Format-Span (($r.Full - $r.Size) / $r.Rate)) }
        else { $status = '{0,6:N1} MB/s' -f ($r.Rate / 1MB) }
        $lines += $r.Label
        if ($r.Full -gt 0) {
            $pct = [math]::Min(100, 100 * $r.Size / $r.Full)
            $bar = ('#' * [int]($pct / 4)).PadRight(25, '.')
            $lines += '  [{0}] {1,5:N1}%  {2,6:N2} / {3:N2} GiB  {4}' -f $bar, $pct, ($r.Size / 1GB), ($r.Full / 1GB), $status
        } else {
            $lines += '  {0,6:N2} GiB (full size unknown)  {1}' -f ($r.Size / 1GB), $status
        }
    }
    Clear-Host
    $lines | ForEach-Object { Write-Host $_ }

    $active = @($rows | Where-Object { -not $_.Done }).Count
    if ($active) { $seenAny = $true }
    if ($UntilDone -and $seenAny -and -not $active) { Write-Host ''; Write-Host 'All downloads are complete.'; break }
    $first = $false
    Start-Sleep -Seconds $Interval
}

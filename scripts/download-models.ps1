<#
.SYNOPSIS
  Download GGUF models into $env:LLAMA_MODELS_DIR (default C:\models), for the NVIDIA and Intel setups.
  Uses curl.exe with resume (-C -), so it is safe to run again after an interruption. Files that are
  already complete are skipped. The model list, with sizes and checksums, is in scripts\models.ps1.
  Watch progress from another window with .\scripts\watch-downloads.ps1

.PARAMETER Only
  One or more model tags, or all. Without it, the script lists the tags and what each machine uses.
  Older names still work: uncensored = moe, big = dense.

.PARAMETER Verify
  Check the SHA-256 of files that were already complete too (about a minute per 20 GB). Files that
  this run downloads are always checked when the publisher lists a checksum.

.EXAMPLE
  .\scripts\download-models.ps1                                   # list the tags
  .\scripts\download-models.ps1 -Only moe,engram-q8,mmproj-q8     # NVIDIA: Qwen4 with launch-qwen.ps1's defaults
  .\scripts\download-models.ps1 -Only muse,muse-mmproj,muse-draft-small,inkling,inkling-mmproj,loyal,loyal-mmproj,small   # NVIDIA: the router's other models
  .\scripts\download-models.ps1 -Only flint,flint-lora,flint-draft          # NVIDIA: launch-flint.ps1
  .\scripts\download-models.ps1 -Only dense,small                 # Intel: Qwen3.8-27B + Qwen3.5-2B
  .\scripts\download-models.ps1 -Only flint-iq3                   # Intel: Flint v1.1 small enough for the Arc 140T (or flint-q2)
  .\scripts\download-models.ps1 -Only moe -Verify
#>
param(
    # Tags from scripts\models.ps1 (checked below, so a new catalogue entry needs no change here).
    [string[]]$Only = @(),
    [switch]$Verify
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\models.ps1"
# -Only a,b through powershell -File arrives as one string.
$Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$allTags = @($Models | ForEach-Object { $_.Tags }) + 'all'
$unknown = @($Only | Where-Object { $allTags -notcontains $_ })
if ($unknown) { throw "Unknown tag(s): $($unknown -join ', '). Known: $($allTags -join ', ')" }

# The model's folder, or $ModelsDir itself for a file an older version of this script put there.
function Get-Destination($Model, $File) {
    $leaf = if ($File.As) { $File.As } else { Split-Path $File.Path -Leaf }
    $flat = Join-Path $ModelsDir $leaf
    if (Test-Path -LiteralPath $flat) { $flat } else { Join-Path (Join-Path $ModelsDir $Model.Folder) $leaf }
}

function Format-GiB([double]$Bytes) { '{0:N2} GiB' -f ($Bytes / 1GB) }

if (-not $Only.Count) {
    Write-Host "Models (pass one or more tags with -Only; files go to a folder per model in $ModelsDir):"
    $Models | ForEach-Object {
        $m = $_
        $size = ($_.Files | ForEach-Object { $_.Size } | Measure-Object -Sum).Sum
        $have = @($_.Files | Where-Object {
            $p = Get-Destination $m $_
            (Test-Path -LiteralPath $p) -and (Get-Item -LiteralPath $p).Length -eq $_.Size }).Count
        [pscustomobject]@{ Tag = $_.Tags -join ', '; Repo = $_.Repo; Size = Format-GiB $size
                           Downloaded = if ($have -eq $_.Files.Count) { 'yes' } elseif ($have) { 'partly' } else { '' } }
    } | Format-Table -AutoSize | Out-Host
    Write-Host 'NVIDIA (nvidia\): moe, engram-q8, mmproj-q8 for launch-qwen.ps1; muse, muse-mmproj, muse-draft-small, inkling, inkling-mmproj, loyal, loyal-mmproj, small for serve-models.ps1; flint, flint-lora, flint-draft for launch-flint.ps1'
    Write-Host 'Intel (intel\):   dense, small, flint-iq3, flint-q2 for run.ps1; moe (and engram-q8) for launch-qwen.ps1'
    return
}

# Windows PowerShell 5.1 turns curl's stderr into error records, which 'Stop' would make fatal.
function Invoke-Curl([string[]]$Arguments) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & curl.exe @Arguments 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw "curl.exe exited with code $LASTEXITCODE" }
}

New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

foreach ($m in $Models) {
    if ($Only -notcontains 'all' -and -not ($m.Tags | Where-Object { $Only -contains $_ })) { continue }
    $rev = if ($m.Rev) { $m.Rev } else { 'main' }
    foreach ($file in $m.Files) {
        $dest = Get-Destination $m $file
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
        $url = "https://huggingface.co/$($m.Repo)/resolve/$rev/$($file.Path)?download=true"
        $have = if (Test-Path -LiteralPath $dest) { (Get-Item -LiteralPath $dest).Length } else { 0 }
        $check = $Verify
        if ($have -eq $file.Size) {
            Write-Host "Already complete: $dest"
        } else {
            if ($have -gt $file.Size) { throw "$dest is bigger than expected ($have bytes, expected $($file.Size)). Delete it and run again." }
            Write-Host ("Downloading [{0}] {1}/{2} ({3}) -> {4}" -f $m.Tags[0], $m.Repo, $file.Path, (Format-GiB $file.Size), $dest)
            Invoke-Curl @('-L', '--fail', '--retry', '5', '-sS', '-C', '-', '-o', $dest, $url)
            $got = (Get-Item -LiteralPath $dest).Length
            if ($got -ne $file.Size) { throw "$dest has $got bytes after the download, expected $($file.Size). Run again to resume." }
            $check = $true
        }
        if ($check -and $file.Sha256) {
            Write-Host "Checking SHA-256 of $dest ..."
            $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($hash -ne $file.Sha256) { throw "SHA-256 mismatch for $dest`n  expected $($file.Sha256)`n  got      $hash`nDelete it and run again." }
            Write-Host '  OK'
        }
    }
}
Get-ChildItem $ModelsDir -Filter *.gguf* -Recurse | Format-Table @{n = 'Folder'; e = { $_.Directory.Name } }, Name, @{n = 'GiB'; e = { [math]::Round($_.Length / 1GB, 2) } }

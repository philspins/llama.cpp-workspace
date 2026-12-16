<#
.SYNOPSIS
  Download the GGUF models used by this workspace into $env:LLAMA_MODELS_DIR (default C:\models).
  Uses curl.exe with resume (-C -), so it is safe to re-run after an interruption.
  The model list lives in intel\models.ps1. Watch progress from another window with
  .\intel\watch-download.ps1

.PARAMETER Only
  One or more model tags: big, small, uncensored, engram-q8, or all. Default: big and small.

.PARAMETER Verify
  After downloading, check SHA-256 for files whose publisher lists a checksum (about a minute per 20 GB).

.EXAMPLE
  .\intel\download-models.ps1                     # big + small
  .\intel\download-models.ps1 -Only small
  .\intel\download-models.ps1 -Only uncensored    # 26.2 GiB, two split files
  .\intel\download-models.ps1 -Only engram-q8 -Verify   # 20.3 GiB Q8_0 embedding table for 'uncensored'
  .\intel\download-models.ps1 -Only all
#>
param(
    [ValidateSet('all', 'big', 'small', 'uncensored', 'engram-q8')][string[]]$Only = @('big', 'small'),
    [switch]$Verify
)

. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\models.ps1"

New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

foreach ($m in $Models) {
    if ($Only -notcontains 'all' -and $Only -notcontains $m.Tag) { continue }
    foreach ($file in $m.Files) {
        $dest = Join-Path $ModelsDir (Split-Path $file.Path -Leaf)
        $url  = "https://huggingface.co/$($m.Repo)/resolve/main/$($file.Path)?download=true"
        $have = if (Test-Path -LiteralPath $dest) { (Get-Item -LiteralPath $dest).Length } else { 0 }
        if ($have -eq $file.Size) {
            Write-Host "Already complete: $dest"
        } else {
            Write-Host ("Downloading [{0}] {1}/{2} ({3:N2} GiB) -> {4}" -f $m.Tag, $m.Repo, $file.Path, ($file.Size / 1GB), $dest)
            Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-C', '-', '-o', $dest, $url)
        }
        if ($Verify -and $file.Sha256) {
            Write-Host "Verifying SHA-256 of $dest ..."
            $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
            if ($hash -ne $file.Sha256) { throw "Checksum mismatch for $dest`n  expected $($file.Sha256)`n  got      $hash" }
            Write-Host "  OK"
        }
    }
}
Get-ChildItem $ModelsDir -Filter *.gguf* | Format-Table Name, @{n = 'GiB'; e = { [math]::Round($_.Length / 1GB, 2) } }

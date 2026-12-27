<#
.SYNOPSIS
  Download the prebuilt Windows CUDA release of llama.cpp from GitHub into nvidia\bin.
  No Visual Studio or CUDA Toolkit needed: the cudart zip has the CUDA runtime DLLs.
  Only an up-to-date NVIDIA driver is needed.
  Checks the downloads against GitHub's SHA-256 and every unpacked file against the zip. The old
  install is replaced only after all checks pass.

.PARAMETER Cuda
  CUDA version of the release build: '12.4' (default; any recent driver) or '13.5' (needs driver 580+).

.PARAMETER Tag
  Release tag, e.g. 'b7400'. Default: the latest release.

.EXAMPLE
  .\nvidia\install-llama.ps1
  .\nvidia\install-llama.ps1 -Cuda 13.5
  .\nvidia\install-llama.ps1 -Tag b7400
#>
param(
    [ValidateSet('12.4', '13.5')][string]$Cuda = '12.4',
    [string]$Tag = 'latest'
)

. "$PSScriptRoot\common.ps1"

# Downloads a release asset and checks it against the SHA-256 that GitHub lists.
function Get-CheckedAsset($Asset, [string]$OutFile) {
    $want = if ("$($Asset.digest)" -match '^sha256:([0-9a-f]{64})$') { $Matches[1] } else { '' }
    if (-not $want) { Write-Warning "GitHub lists no SHA-256 for $($Asset.name): the download is not checked." }
    for ($try = 1; $try -le 3; $try++) {
        Write-Host "Downloading $($Asset.name)"
        Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-o', $OutFile, $Asset.browser_download_url)
        if (-not $want -or (Get-FileHash -LiteralPath $OutFile -Algorithm SHA256).Hash -eq $want) { return }
        Write-Warning "$($Asset.name) does not match its SHA-256 (try $try of 3)."
    }
    throw "$($Asset.name) is still damaged after 3 downloads. Nothing was installed."
}

# Unpacks a zip and compares each file on disk with a second read of the zip. Unpacks a bad file again.
function Expand-CheckedZip([string]$Zip, [string]$Dir) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $files = @($archive.Entries | Where-Object Name)
        foreach ($e in $files) {
            $path = Join-Path $Dir $e.FullName
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
            $ok = $false
            for ($try = 1; -not $ok -and $try -le 5; $try++) {
                try {
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $path, $true)
                    $stream = $e.Open()
                    try { $want = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
                    $ok = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $want
                    if (-not $ok) { Write-Warning "$($e.Name) does not match the zip (try $try of 5)." }
                } catch { Write-Warning "$($e.Name): $($_.Exception.Message) (try $try of 5)" }
            }
            if (-not $ok) { throw "Could not unpack $($e.Name) correctly. Nothing was installed. Check this PC's RAM and disk." }
        }
        Write-Host "Unpacked and checked $($files.Count) files from $(Split-Path -Leaf $Zip)"
    } finally { $archive.Dispose() }
}

Show-Gpu

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$headers = @{ 'User-Agent' = 'llama-cpp-install-script' }
$cv = [regex]::Escape($Cuda)
$mainRe   = "^llama-.*bin-win-cuda-$cv-x64\.zip$"
$cudartRe = "^cudart-.*win-cuda-$cv-x64\.zip$"

# The bNNNNN builds that carry the binaries are published as prereleases, and GitHub's
# "latest" release (e.g. v1.2.0) has no binaries. So for 'latest', take the newest release
# that has both CUDA zips.
$candidates = if ($Tag -eq 'latest') {
    Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=20' -Headers $headers
} else {
    @(Invoke-RestMethod -Uri "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$Tag" -Headers $headers)
}
$release = $null
foreach ($r in $candidates) {
    $main   = $r.assets | Where-Object { $_.name -match $mainRe } | Select-Object -First 1
    $cudart = $r.assets | Where-Object { $_.name -match $cudartRe } | Select-Object -First 1
    if ($main -and $cudart) { $release = $r; break }
}
if (-not $release) {
    $names = ($candidates | ForEach-Object { $_.assets.name } | Where-Object { $_ -match 'win-cuda' } | Sort-Object -Unique) -join "`n  "
    throw "No release ($Tag) has CUDA $Cuda x64 assets. Windows CUDA assets found:`n  $names"
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("llama-cuda-" + [guid]::NewGuid())
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
# Next to bin\, so the last step is a rename and not a copy.
$staging = Join-Path $PSScriptRoot 'bin-new'
try {
    foreach ($a in $main, $cudart) { Get-CheckedAsset $a (Join-Path $tmp $a.name) }

    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $staging | Out-Null
    Expand-CheckedZip (Join-Path $tmp $main.name) $staging

    # If the zip has a top-level folder, move its contents up so llama-server.exe sits in bin\.
    $server = Get-ChildItem -LiteralPath $staging -Recurse -Filter llama-server.exe | Select-Object -First 1
    if (-not $server) { throw "llama-server.exe not found in $($main.name)" }
    if ($server.DirectoryName -ne (Resolve-Path -LiteralPath $staging).Path) {
        $sub = $server.DirectoryName
        Get-ChildItem -LiteralPath $sub -Force | Move-Item -Destination $staging
        Remove-Item -LiteralPath $sub -Recurse -Force
    }
    # The CUDA runtime DLLs go next to the programs.
    Expand-CheckedZip (Join-Path $tmp $cudart.name) $staging
    Set-Content -LiteralPath (Join-Path $staging 'VERSION.txt') -Value "$($release.tag_name) cuda-$Cuda" -Encoding ascii

    # Replace the old install so no stale DLLs from another version are left behind.
    if (Test-Path -LiteralPath $PrebuiltDir) { Remove-Item -LiteralPath $PrebuiltDir -Recurse -Force }
    Move-Item -LiteralPath $staging -Destination $PrebuiltDir
} finally {
    Remove-Item -LiteralPath $tmp, $staging -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "Installed llama.cpp $($release.tag_name) (CUDA $Cuda) to $PrebuiltDir"
# Should list the GPU as a CUDA device.
& (Join-Path $PrebuiltDir 'llama-server.exe') --list-devices

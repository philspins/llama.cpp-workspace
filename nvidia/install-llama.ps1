<#
.SYNOPSIS
  Download the prebuilt Windows CUDA release of llama.cpp from GitHub into nvidia\bin.
  No Visual Studio or CUDA Toolkit needed: the cudart zip has the CUDA runtime DLLs.
  Only an up-to-date NVIDIA driver is needed.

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
try {
    foreach ($a in $main, $cudart) {
        Write-Host "Downloading $($a.name)"
        Invoke-Native curl.exe @('-L', '--fail', '--retry', '5', '-sS', '-o', (Join-Path $tmp $a.name), $a.browser_download_url)
    }

    # Replace the old install so no stale DLLs from another version are left behind.
    if (Test-Path -LiteralPath $PrebuiltDir) { Remove-Item -LiteralPath $PrebuiltDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $PrebuiltDir | Out-Null
    Expand-Archive -LiteralPath (Join-Path $tmp $main.name) -DestinationPath $PrebuiltDir

    # If the zip has a top-level folder, move its contents up so llama-server.exe sits in bin\.
    $server = Get-ChildItem -LiteralPath $PrebuiltDir -Recurse -Filter llama-server.exe | Select-Object -First 1
    if (-not $server) { throw "llama-server.exe not found in $($main.name)" }
    if ($server.DirectoryName -ne (Resolve-Path $PrebuiltDir).Path) {
        $sub = $server.DirectoryName
        Get-ChildItem -LiteralPath $sub -Force | Move-Item -Destination $PrebuiltDir
        Remove-Item -LiteralPath $sub -Recurse -Force
    }
    # The CUDA runtime DLLs go next to the programs.
    Expand-Archive -LiteralPath (Join-Path $tmp $cudart.name) -DestinationPath $PrebuiltDir -Force
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Set-Content -LiteralPath (Join-Path $PrebuiltDir 'VERSION.txt') -Value "$($release.tag_name) cuda-$Cuda" -Encoding ascii
Write-Host "Installed llama.cpp $($release.tag_name) (CUDA $Cuda) to $PrebuiltDir"
# Should list the GPU as a CUDA device.
& (Join-Path $PrebuiltDir 'llama-server.exe') --list-devices

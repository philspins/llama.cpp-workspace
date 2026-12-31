<#
.SYNOPSIS
  Move the llama.cpp source folder (a Git submodule) to another upstream release.

  Default: the release installed in nvidia\bin, so that source and programs match. Without one, give -Tag.
  Nothing is committed: test first, then commit the new version yourself.

.EXAMPLE
  .\scripts\update-llama.ps1                 # after .\nvidia\install-llama.ps1
  .\scripts\update-llama.ps1 -Tag b13732
#>
param([string]$Tag = '')
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'nvidia\common.ps1')
$root = Split-Path -Parent $PSScriptRoot
$src = Join-Path $root 'llama.cpp'

if (-not $Tag) { $Tag = Get-BuildRef $PrebuiltDir }
if (-not $Tag) { throw "No release in $PrebuiltDir. Give one, for example -Tag b13732 (https://github.com/ggml-org/llama.cpp/releases)." }
if ($Tag -notmatch '^b\d+$') { throw "'$Tag' is not a release tag like b13732." }

Invoke-Native git @('-C', $root, 'submodule', 'sync', '--quiet', '--', 'llama.cpp')
# Only on a fresh clone: on an existing folder this would undo an update that is not committed yet.
if (-not (Test-Path -LiteralPath (Join-Path $src '.git'))) { Invoke-Native git @('-C', $root, 'submodule', 'update', '--init', '--', 'llama.cpp') }
$changes = @(Invoke-Native git @('-C', $src, 'status', '--porcelain'))
if ($changes) { throw "llama.cpp has local changes, nothing done:`n$($changes -join "`n")" }

$old = Invoke-Native git @('-C', $src, 'rev-parse', '--short', 'HEAD')
try { Invoke-Native git @('-C', $src, 'fetch', 'origin', "+refs/tags/${Tag}:refs/tags/$Tag") }
catch { throw "Could not fetch $Tag. Does the release exist? If git reported an inflate error: Git for Windows 2.51.0 has that bug, update Git." }
Invoke-Native git @('-C', $src, 'checkout', '--quiet', '--detach', "refs/tags/$Tag")
$new = Invoke-Native git @('-C', $src, 'rev-parse', '--short', 'HEAD')

if ($old -eq $new) { Write-Host "llama.cpp is at $Tag ($new) already."; return }
Write-Host "llama.cpp: $old -> $Tag ($new). Rebuild and test what uses the source, then commit:"
Write-Host "  git commit -m `"llama.cpp : update to $Tag`" -- llama.cpp"

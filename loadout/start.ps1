<#
.SYNOPSIS
  Starts Loadout, the local model manager, and opens it in the browser.
.DESCRIPTION
  Installs the npm packages and builds the web app when needed, then runs the server on
  0.0.0.0 (all IPv4 addresses, no login), or the address given with -ListenOn. Needs Node.js
  22.18 or newer.
.EXAMPLE
  .\loadout\start.ps1
.EXAMPLE
  .\loadout\start.ps1 -Port 9000 -NoBrowser
.EXAMPLE
  .\loadout\start.ps1 -ListenOn 127.0.0.1   # this machine only
.EXAMPLE
  .\loadout\start.ps1 -Rebuild     # after you change the web app
#>
param(
    [ValidateRange(1024, 65535)][int]$Port = 8642,
    [string]$ListenOn = '0.0.0.0',
    [switch]$NoBrowser,
    [switch]$Rebuild
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command node.exe -ErrorAction SilentlyContinue)) {
    throw 'node.exe not found. Install Node.js 22.18 or newer from https://nodejs.org'
}

Push-Location $PSScriptRoot
try {
    if (-not (Test-Path -LiteralPath 'node_modules')) {
        & npm.cmd ci
        if ($LASTEXITCODE -ne 0) { throw "npm ci exited with code $LASTEXITCODE" }
    }
    if ($Rebuild -or -not (Test-Path -LiteralPath 'web\dist\index.html')) {
        & npm.cmd run build
        if ($LASTEXITCODE -ne 0) { throw "npm run build exited with code $LASTEXITCODE" }
    }

    $env:LOADOUT_PORT = "$Port"
    $env:LOADOUT_HOST = $ListenOn
    if (-not $NoBrowser) {
        # the server needs a moment to listen, so open the page from a background job
        Start-Job -ArgumentList $Port -ScriptBlock {
            param($p)
            Start-Sleep -Seconds 2
            Start-Process "http://127.0.0.1:$p"
        } | Out-Null
    }
    & node.exe --disable-warning=ExperimentalWarning server\src\main.ts
}
finally { Pop-Location }

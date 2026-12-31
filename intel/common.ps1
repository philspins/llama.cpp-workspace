# Shared helpers for the Intel (Arc iGPU / NPU) llama.cpp workspace scripts.
# Dot-source this file:  . "$PSScriptRoot\common.ps1"

$ErrorActionPreference = 'Stop'

$RepoRoot   = Split-Path -Parent $PSScriptRoot
# The upstream llama.cpp tree, nested one level down so this workspace can hold its own folders.
$SrcRoot    = Join-Path $RepoRoot 'llama.cpp'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\model-path.ps1')   # $ModelsDir, Get-ModelPath

$VsVarsCandidates = @(
    'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat',
    'C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat',
    'C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat',
    'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat'
)
$OneApiCandidates = @(
    'C:\Program Files (x86)\Intel\oneAPI\setvars.bat',
    'C:\Program Files\Intel\oneAPI\setvars.bat'
)
# llama.cpp's OpenVINO backend tracks recent OpenVINO releases (upstream pins 2026.5 in
# .devops/openvino.Dockerfile); 2026.1 fails to compile it. Override with $env:OPENVINO_ROOT.
$OpenVinoCandidates = @(
    $(if ($env:OPENVINO_ROOT) { Join-Path $env:OPENVINO_ROOT 'setupvars.bat' }),
    (Join-Path $env:LOCALAPPDATA 'Programs\OpenVINO\openvino_2026.5\setupvars.bat'),
    'C:\Program Files (x86)\Intel\openvino_2026\setupvars.bat',
    'C:\Program Files (x86)\Intel\openvino_2026.1.0\setupvars.bat',
    'C:\Program Files (x86)\Intel\openvino_2026.0\setupvars.bat'
)

# Runs a native program and throws on a non-zero exit code. Windows PowerShell 5.1
# turns a native tool's stderr (cmake status, curl progress) into error records when
# output is redirected, which 'Stop' would make fatal, so relax it for the call.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw "$Exe exited with code $LASTEXITCODE" }
}

# True when a patch file (intel\patches) can be applied to llama.cpp, or with -Applied, when it is applied already.
function Test-LlamaPatch([string]$Patch, [switch]$Applied) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & git -C $SrcRoot apply --check $(if ($Applied) { '--reverse' }) $Patch 2>&1 | Out-Null } finally { $ErrorActionPreference = $prev }
    $LASTEXITCODE -eq 0
}
function Undo-LlamaPatches([string[]]$Patches) {
    foreach ($p in $Patches) { if (Test-LlamaPatch $p -Applied) { Invoke-Native git @('-C', $SrcRoot, 'apply', '--reverse', $p) } }
}

function Find-First([string[]]$Paths, [string]$What) {
    $hit = $Paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $hit) { throw "$What not found. Checked: $($Paths -join '; ')" }
    return $hit
}

# Runs one or more .bat files in a cmd.exe session and copies the resulting
# environment variables into the current PowerShell session.
function Import-BatEnvironment([string[]]$Bats) {
    # Each entry is a command line: a quoted .bat path optionally followed by arguments.
    # A temporary .cmd file avoids cmd.exe /c quoting problems with "(x86)" paths.
    # Output and stderr of the .bat files are discarded (vcvars64.bat prints harmless
    # "vswhere.exe is not recognized" noise); a marker separates the `set` dump.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("llama-env-" + [guid]::NewGuid() + '.cmd')
    # oneAPI's setvars.bat does `pushd <dir> & call vars.bat`, which breaks if
    # NoDefaultCurrentDirectoryInExePath is set (some sandboxed/agent shells set it).
    $lines = @('@echo off', 'set NoDefaultCurrentDirectoryInExePath=')
    foreach ($b in $Bats) {
        $cmdline = if ($b.StartsWith('"')) { $b } else { "`"$b`"" }
        $lines += "call $cmdline >nul 2>&1"
        $lines += 'if errorlevel 1 exit /b 1'
    }
    $lines += 'echo ===ENV==='
    $lines += 'set'
    Set-Content -LiteralPath $tmp -Value $lines -Encoding ascii
    try {
        $out = & cmd.exe /d /c $tmp 2>$null
        $code = $LASTEXITCODE
    } finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    if ($code -ne 0) { throw "Failed to initialise environment from: $($Bats -join ', ')" }
    $inEnv = $false
    foreach ($line in $out) {
        if ($line -eq '===ENV===') { $inEnv = $true; continue }
        if ($inEnv -and $line -match '^([^=]+)=(.*)$') { Set-Item -Path ("Env:" + $matches[1]) -Value $matches[2] }
    }
}

function Use-VsEnv      { Import-BatEnvironment @(Find-First $VsVarsCandidates "Visual Studio 2022 vcvars64.bat") }
function Use-OneApiEnv {
    # setvars.bat only auto-detects full VS editions; point it at whichever VS 2022
    # install vcvars64.bat lives in (e.g. Build Tools) so it can set up MSVC too.
    $vcvars = Find-First $VsVarsCandidates 'Visual Studio 2022 vcvars64.bat'
    $env:VS2022INSTALLDIR = (Resolve-Path (Join-Path (Split-Path $vcvars) '..\..\..')).Path
    Import-BatEnvironment @("`"$(Find-First $OneApiCandidates 'Intel oneAPI setvars.bat')`" intel64 --force")
}
function Use-OpenVinoEnv { Import-BatEnvironment @((Find-First $OpenVinoCandidates 'OpenVINO setupvars.bat')) }

function Get-BuildDir([string]$Backend) {
    switch ($Backend) {
        'sycl'     { Join-Path $RepoRoot 'build\ReleaseSYCL' }
        'openvino' { Join-Path $RepoRoot 'build\ReleaseOV' }
        'vulkan'   { Join-Path $RepoRoot 'build\ReleaseVulkan' }
        'cpu'      { Join-Path $RepoRoot 'build\ReleaseCPU' }
        default    { throw "Unknown backend '$Backend' (expected sycl|openvino|vulkan|cpu)" }
    }
}

# Prepares the runtime environment a backend's binaries need (DLL search path etc).
function Use-BackendRuntime([string]$Backend) {
    switch ($Backend) {
        'sycl'     { Use-OneApiEnv }
        'openvino' { Use-OpenVinoEnv }
        default    { }
    }
}

# --- Memory measurement for tuning (bench.ps1, find-max-ctx.ps1) ---------------------------------
# The Arc iGPU has no dedicated memory: its "VRAM" is system RAM that Windows lends to the GPU.
# Windows reports that as "Shared Usage" in the GPU Adapter Memory counters (summed over adapters).
function Get-GpuMemMiB {
    try {
        $v = (Get-Counter '\GPU Adapter Memory(*)\Shared Usage' -ErrorAction Stop).CounterSamples |
             Measure-Object -Property CookedValue -Sum
        [int]($v.Sum / 1MB)
    } catch { 0 }
}
# GPU memory in MiB that the scripts let a backend use. Vulkan reports this total for the Arc 140T with 32 GB RAM.
function Get-GpuLimitMiB([string]$Backend) { if ($Backend -eq 'vulkan') { 18343 } else { 16384 } }
function Get-FreeRamMiB { [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB) }
function Get-TotalRamMiB { [int]((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1KB) }

# Loads a saved prompt (scripts\prompt-cache.ps1) from a second process once the server on $Port is up.
function Start-PromptCacheRestore([string]$Name, [int]$Port) {
    $root = Split-Path -Parent $PSScriptRoot
    if (-not (Test-Path -LiteralPath (Join-Path $root "prompt-cache\$Name.json"))) {
        Write-Host "Prompt cache '$Name' is empty. Fill it with .\scripts\prompt-cache.ps1 learn (or save) -Name $Name."
        return
    }
    $script = Join-Path $root 'scripts\prompt-cache.ps1'
    Start-Process powershell.exe -NoNewWindow -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"",
        'restore', '-Name', $Name, '-Server', "http://127.0.0.1:$Port", '-WaitSec', '600'
}

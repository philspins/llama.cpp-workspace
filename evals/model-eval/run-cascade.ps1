# Full evaluation of Nemotron Cascade 3: speed, quality, recall. Waits for running downloads and for run-dory.ps1. Run again to continue.
$ps = 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'
function Step([string]$Script, [string[]]$A) { & $ps[0] $ps[1..4] $Script @A; if ($LASTEXITCODE) { throw "$Script failed" } }
while (Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File\s+\S*(run-dory|download-models)\.ps1' }) { Start-Sleep 10 }
Step "$PSScriptRoot\..\..\scripts\download-models.ps1" '-Only', 'cascade3', '-Verify'
Step "$PSScriptRoot\speed-cascade.ps1"
Step "$PSScriptRoot\quality-parallel.ps1" '-Name', 'cascade3', '-Launcher', 'launch-nemotron.ps1', '-Settings', 'Model=cascade3', '-Slots', '4'
Step "$PSScriptRoot\quality.ps1" '-Names', 'cascade3', '-Parts', 'longctx'

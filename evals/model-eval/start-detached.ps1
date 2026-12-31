# Starts a script of this folder as its own process, so that it keeps running when the calling session ends.
param([string]$Script, [string]$Arguments = '')
$c = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\$Script`" $Arguments"
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $c; CurrentDirectory = $PSScriptRoot; ProcessStartupInformation = (New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]7 }) }
$d = "$PSScriptRoot\..\..\nvidia\tune-results\model-eval"; New-Item -ItemType Directory -Force $d | Out-Null
Set-Content "$d\pid.txt" $r.ProcessId; "started $Script, pid $($r.ProcessId), code $($r.ReturnValue)"

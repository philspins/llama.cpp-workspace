<#
.SYNOPSIS
  Register a scheduled task that runs update-hosts.ps1 at startup and every 5 minutes,
  so http://llama.local keeps pointing at this machine's current DHCP address.
  Run once from an ADMIN PowerShell.

.PARAMETER Name
  Task name. Default: 'Update llama hosts'.

.PARAMETER Remove
  Delete the task instead of registering it.

.EXAMPLE
  .\nvidia\setup-task.ps1
  .\nvidia\setup-task.ps1 -Remove
#>
param(
    [string]$Name = 'Update llama hosts',
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

if ($Remove) {
    Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Removed task '$Name' (if it existed)."
    return
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    throw 'Run this from an admin PowerShell: writing the hosts file needs admin rights.'
}

$script = Join-Path $PSScriptRoot 'update-hosts.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`""
$trigger1 = New-ScheduledTaskTrigger -AtStartup
$trigger2 = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes 5)

Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger1, $trigger2 -RunLevel Highest -Force | Out-Null
Write-Host "Registered '$Name'. Test with: Start-ScheduledTask -TaskName '$Name'; Get-Content $env:SystemRoot\System32\drivers\etc\hosts"
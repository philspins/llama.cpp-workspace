# Conversation Export: llama-server custom URL setup

## Goal
Configure a llama.cpp `llama-server` instance on a Windows 11 machine (launched from PowerShell) so it's accessible via a custom URL on the local network instead of a raw IP address. The server already listens on `0.0.0.0`. The network uses dynamic DHCP and the server has no static IP.

## Decisions made
- **Approach:** hosts-file entry mapping `llama.local` → server IP (chosen over DNS/reverse proxy since it's LAN-only).
- **Problem:** the hosts file is static, but the server's IP changes via DHCP.
- **Plan:** try mDNS first (`http://<hostname>.local:8080`), and if that fails, use a PowerShell script that rewrites the hosts entry, scheduled at startup and every 5 minutes.

## Script 1: `C:\Scripts\update-hosts.ps1`

```powershell
# Get the IP of the active network connection
$ip = (Get-NetIPConfiguration |
    Where-Object { $_.IPv4DefaultGateway -ne $null } |
    Select-Object -First 1).IPv4Address.IPAddress

$entry = "llama.local $ip"
$hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$content = Get-Content $hosts

if ($content -match 'llama\.local') {
    $content -replace '.*llama\.local.*', $entry | Set-Content $hosts
} else {
    Add-Content $hosts $entry
}
```

## Script 2: Scheduled task setup (run once in admin PowerShell)

```powershell
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File C:\Scripts\update-hosts.ps1"
$trigger1 = New-ScheduledTaskTrigger -AtStartup
$trigger2 = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName "Update llama hosts" `
    -Action $action -Trigger $trigger1,$trigger2 -RunLevel Highest
```

## Notes / caveats
- Hosts file edits require admin rights → task runs with `-RunLevel Highest`.
- The hosts entry only applies to the machine it's written on; other LAN devices would need their own entries (or use mDNS, which works network-wide).
- Access URL once set up: `http://llama.local:8080` (adjust port to match llama-server).

## Suggested prompt for Claude Code

> Using the conversation export above, add these to my server repo: the `update-hosts.ps1` script under a `scripts/` directory, a `setup-task.ps1` (or documented command) to register the scheduled task, and a short README section explaining the setup and the mDNS alternative.

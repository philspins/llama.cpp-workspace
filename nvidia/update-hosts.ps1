# Writes a hosts entry so the server can be reached at http://llama.local:<port> instead of a raw IP.
# The server's DHCP address changes, so setup-task.ps1 runs this at startup and every 5 minutes.
# Needs admin rights to write the hosts file. See README.md, "A name for the server".
param(
    [string]$HostName_ = 'llama.local'
)

$ErrorActionPreference = 'Stop'

$ip = (Get-NetIPConfiguration |
    Where-Object { $_.IPv4DefaultGateway -ne $null } |
    Select-Object -First 1).IPv4Address.IPAddress
if (-not $ip) { throw 'No IPv4 address with a default gateway found' }

$entry = "$HostName_ $ip"
$hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$pattern = "^\s*\S+\s+$([regex]::Escape($HostName_))\s*$"
$content = Get-Content -LiteralPath $hosts

# Runs every 5 minutes: leave the file alone unless the entry is missing or wrong.
$line = $content | Where-Object { $_ -match $pattern } | Select-Object -First 1
if ($line -eq $entry) { return }

if ($content -match [regex]::Escape($HostName_)) {
    $content -replace $pattern, $entry | Set-Content -LiteralPath $hosts
} else {
    Add-Content -LiteralPath $hosts $entry
}
Write-Host "hosts: $entry"
<#
.SYNOPSIS
  Install Atomic Chat (https://github.com/AtomicBot-ai/Atomic-Chat) on this Windows machine, and start,
  stop or check it here or on another computer on your network.

.DESCRIPTION
  install        Run on the computer that will run Atomic Chat. Downloads the release installer from
                 GitHub, checks its SHA-256 and its Authenticode signature, installs it for the current
                 user (no admin needed; it updates an older install) and registers the "Atomic Chat"
                 scheduled task that 'launch' uses. Run it again to update.
  launch [host]  Starts Atomic Chat on [host] (default: this computer) on the desktop of the user who ran
                 'install', and waits until its OpenAI-compatible API answers on port 1337. That user
                 must be signed in on [host] (a locked screen is fine).
  stop [host]    Closes Atomic Chat and the engines it started.
  status [host]  Shows the installed version, whether it runs, and whether the API answers.
  enable-remote  Run once on the Atomic Chat computer, from an ADMIN PowerShell. Turns on PowerShell
                 remoting (WinRM, TCP 5985), which 'launch/stop/status <host>' use, and opens TCP 1337
                 (the API) in the firewall for private networks.
  trust <host>   Run once on each computer you launch FROM, from an ADMIN PowerShell. Adds <host> to
                 the WinRM TrustedHosts list (needed when the computers are not in a domain).
  save-credential <host>
                 Asks for the account on <host> (e.g. dark-quasar\phill), checks it, and saves it for
                 'launch/stop/status <host>', so you do not need -Credential each time. The password is
                 encrypted for your user on this computer (DPAPI) and stored in your profile folder. Run it
                 again after the password changes.

  To use the API from other computers, also turn on LAN access once in the app: Settings -> Local API
  Server -> Remote access -> Local network. The app asks you to set an API key for it. Clients then use
  http://<host>:1337/v1 with that key. Without this the API listens on 127.0.0.1 only, and 'launch'
  from another computer still starts the app but cannot reach the API.

.PARAMETER ComputerName
  The computer for launch/stop/status (IP address or host name, e.g. dark-quasar.local). Empty = this one.

.PARAMETER Credential
  Account on ComputerName for remoting. Default: the one saved with 'save-credential', else your
  current sign-in, which works when both computers have the same user name and password.
  For a Microsoft account, use <host>\<user> and the account password (a Windows Hello PIN does not
  work over the network). <host> must have seen that password at a sign-in: if "only allow Windows
  Hello sign-in" is on there, turn it off and sign in there once with the password.

.PARAMETER Tag
  Release tag for 'install', e.g. 'v2.7.3'. Default: the latest release.

.PARAMETER ApiPort
  Port of the app's local API server. Change it only if you changed it in the app.

.PARAMETER WaitSeconds
  How long 'launch' waits for the API to answer.

.EXAMPLE
  .\atomic-chat\atomic-chat.ps1 install
  .\atomic-chat\atomic-chat.ps1 install -Tag v2.7.3
  .\atomic-chat\atomic-chat.ps1 enable-remote                      # admin, on the Atomic Chat computer
  .\atomic-chat\atomic-chat.ps1 trust dark-quasar.local            # admin, on the computer you launch from
  .\atomic-chat\atomic-chat.ps1 save-credential dark-quasar.local  # on the computer you launch from
  .\atomic-chat\atomic-chat.ps1 launch dark-quasar.local
  .\atomic-chat\atomic-chat.ps1 launch dark-quasar.local -Credential (Get-Credential)
  .\atomic-chat\atomic-chat.ps1 status dark-quasar.local
  .\atomic-chat\atomic-chat.ps1 stop dark-quasar.local
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('install', 'launch', 'stop', 'status', 'enable-remote', 'trust', 'save-credential')][string]$Action,
    [Parameter(Position = 1)][string]$ComputerName,
    [pscredential]$Credential,
    [string]$Tag = 'latest',
    [ValidateRange(1, 65535)][int]$ApiPort = 1337,
    [ValidateRange(0, 600)][int]$WaitSeconds = 90
)
$ErrorActionPreference = 'Stop'

$Repo = 'AtomicBot-ai/Atomic-Chat'
$TaskName = 'Atomic Chat'
# Subject of the certificate that signs the official Windows installers.
$Signer = 'O=AtomicMail Systems OU'

if ($ComputerName -and $Action -in 'install', 'enable-remote') { throw "'$Action' works on this computer only: run it on $ComputerName itself." }
if ($Action -in 'trust', 'save-credential' -and -not $ComputerName) { throw "'$Action' needs the host name, e.g. .\atomic-chat.ps1 $Action dark-quasar.local" }

$CredFile = if ($ComputerName) { Join-Path $HOME ('.atomic-chat-' + ($ComputerName.ToLower() -replace '[^\w.-]', '_') + '.xml') }
if ($ComputerName -and -not $Credential -and $Action -in 'launch', 'stop', 'status' -and (Test-Path -LiteralPath $CredFile)) {
    $Credential = Import-Clixml -LiteralPath $CredFile
}

function Test-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Runs on the Atomic Chat computer, here or through WinRM, so it must not use anything from outside it.
$OnHost = {
    param([string]$Op, [string]$TaskName, [int]$ApiPort, [int]$WaitSeconds, [bool]$Remote, [string]$Url)
    $ErrorActionPreference = 'Stop'

    function Test-Api([string]$Base) {
        try {
            Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 "$Base/v1/models" | Out-Null
            return 'up'
        } catch {
            $resp = $_.Exception.Response
            if (-not $resp) { return 'down' }
            $code = [int]$resp.StatusCode
            if ($code -in 401, 403) { return 'up (needs the API key)' }
            return "answers HTTP $code"
        }
    }

    function Get-Install {
        foreach ($hive in 'HKCU:', 'HKLM:') {
            $k = Get-ItemProperty "$hive\Software\Microsoft\Windows\CurrentVersion\Uninstall\Atomic Chat" -ErrorAction SilentlyContinue
            if ($k -and $k.InstallLocation) {
                $dir = $k.InstallLocation.Trim('"')
                $bin = if ($k.MainBinaryName) { $k.MainBinaryName } else { 'Atomic-Chat.exe' }
                return [pscustomobject]@{ Dir = $dir; Exe = (Join-Path $dir $bin); Version = $k.DisplayVersion }
            }
        }
        return $null
    }

    function Get-AppProcess($inst) {
        $name = [IO.Path]::GetFileNameWithoutExtension($inst.Exe)
        @(Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $inst.Exe })
    }

    function Get-Status {
        $inst = Get-Install
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Computer  = $env:COMPUTERNAME
            Installed = [bool]$inst
            Version   = if ($inst) { $inst.Version } else { $null }
            Exe       = if ($inst) { $inst.Exe } else { $null }
            Running   = if ($inst) { (Get-AppProcess $inst).Count -gt 0 } else { $false }
            Task      = [bool]$task
            Api       = Test-Api "http://127.0.0.1:$ApiPort"
        }
    }

    switch ($Op) {
        'probe' { return Test-Api $Url }
        'status' { return Get-Status }
        'launch' {
            $inst = Get-Install
            if (-not $inst) { throw "Atomic Chat is not installed on $env:COMPUTERNAME. Run '.\atomic-chat.ps1 install' there." }
            if ((Get-AppProcess $inst).Count -eq 0) {
                if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
                    # The task starts the app in the signed-in user's desktop session; a process started by WinRM would have no desktop.
                    Start-ScheduledTask -TaskName $TaskName
                } elseif (-not $Remote) {
                    Start-Process -FilePath $inst.Exe
                } else {
                    throw "Task '$TaskName' is missing on $env:COMPUTERNAME. Run '.\atomic-chat.ps1 install' there."
                }
                $deadline = (Get-Date).AddSeconds(15)
                while ((Get-AppProcess $inst).Count -eq 0 -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
                if ((Get-AppProcess $inst).Count -eq 0) {
                    $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction SilentlyContinue
                    throw "Atomic Chat did not start on $env:COMPUTERNAME (task result: $($info.LastTaskResult)). The task runs only while its user is signed in there."
                }
            }
            $deadline = (Get-Date).AddSeconds($WaitSeconds)
            while ((Test-Api "http://127.0.0.1:$ApiPort") -eq 'down' -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
            return Get-Status
        }
        'stop' {
            $inst = Get-Install
            if (-not $inst) { return Get-Status }
            # /T also ends the engine processes (llama-server etc.) that the app started.
            foreach ($p in Get-AppProcess $inst) { & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null }
            Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($inst.Dir, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
            return Get-Status
        }
    }
}

function Invoke-OnHost([string]$Op) {
    $hostArgs = @($Op, $TaskName, $ApiPort, $WaitSeconds, [bool]$ComputerName, '')
    if (-not $ComputerName) { return & $OnHost @hostArgs }
    $p = @{ ComputerName = $ComputerName; ScriptBlock = $OnHost; ArgumentList = $hostArgs }
    if ($Credential) { $p.Credential = $Credential }
    try {
        Invoke-Command @p | Select-Object * -ExcludeProperty PSComputerName, RunspaceId, PSShowComputerName
    } catch [System.Management.Automation.Remoting.PSRemotingTransportException] {
        throw "Cannot reach $ComputerName over WinRM: $($_.Exception.Message)`nOn $ComputerName run '.\atomic-chat.ps1 enable-remote' (admin). Here run '.\atomic-chat.ps1 trust $ComputerName' (admin). If the user names or passwords differ, run '.\atomic-chat.ps1 save-credential $ComputerName' or add -Credential (Get-Credential)."
    }
}

# Probes the API from this computer. A host name can resolve to IPv6 first while the app listens on IPv4, so use an IPv4 address.
function Test-LanApi {
    $target = $ComputerName
    try {
        $v4 = [Net.Dns]::GetHostAddresses($ComputerName) | Where-Object AddressFamily -eq 'InterNetwork' | Select-Object -First 1
        if ($v4) { $target = $v4.IPAddressToString }
    } catch { }
    & $OnHost 'probe' $TaskName $ApiPort 0 $false "http://${target}:$ApiPort"
}

function Show-Status($s) {
    $where = if ($ComputerName) { $ComputerName } else { 'this computer' }
    if (-not $s.Installed) { Write-Host "Atomic Chat is not installed on $where."; return }
    Write-Host "Computer:  $($s.Computer)"
    Write-Host "Version:   $($s.Version)  ($($s.Exe))"
    Write-Host "Running:   $(if ($s.Running) { 'yes' } else { 'no' })"
    Write-Host "Task:      $(if ($s.Task) { "'$TaskName' registered" } else { "'$TaskName' missing (run install)" })"
    Write-Host "API there: $($s.Api) at http://127.0.0.1:$ApiPort/v1"
    if ($ComputerName -and $s.Running) {
        $lan = Test-LanApi
        Write-Host "API here:  $lan at http://${ComputerName}:$ApiPort/v1"
        if ($lan -eq 'down' -and $s.Api -ne 'down') {
            Write-Host "           Not reachable over the network: in the app turn on Settings -> Local API Server -> Remote access -> Local network, and run 'enable-remote' on $ComputerName for the firewall rule."
        }
    }
}

function Install-AtomicChat {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'atomic-chat-install-script' }
    $url = if ($Tag -eq 'latest') { "https://api.github.com/repos/$Repo/releases/latest" } else { "https://api.github.com/repos/$Repo/releases/tags/$Tag" }
    $release = Invoke-RestMethod -Uri $url -Headers $headers
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    $asset = $release.assets | Where-Object { $_.name -match "^Atomic\.Chat_.+_$arch-setup\.exe$" } | Select-Object -First 1
    if (-not $asset) { throw "Release $($release.tag_name) has no Windows $arch installer. Assets: $(($release.assets.name) -join ', ')" }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('atomic-chat-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $setup = Join-Path $tmp $asset.name
        Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size / 1MB)) MB) from $($release.tag_name)"
        & curl.exe -L --fail --retry 5 -sS -o $setup $asset.browser_download_url
        if ($LASTEXITCODE -ne 0) { throw "curl.exe exited with code $LASTEXITCODE" }

        if ($asset.digest -match '^sha256:(?<h>[0-9a-f]{64})$') {
            $hash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash
            if ($hash -ne $Matches['h']) { throw "SHA-256 mismatch for $($asset.name): got $hash, GitHub says $($Matches['h'])." }
        } else {
            Write-Warning "GitHub gave no SHA-256 for $($asset.name); checking the signature only."
        }
        $sig = Get-AuthenticodeSignature -LiteralPath $setup
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notlike "*$Signer*") {
            throw "$($asset.name) signature is not trusted: status $($sig.Status), signer '$($sig.SignerCertificate.Subject)'. Expected a valid signature with '$Signer'."
        }

        # The installer cannot replace files that are in use.
        $was = & $OnHost 'stop' $TaskName $ApiPort 0 $false ''
        if ($was.Installed) { Write-Host "Updating from $($was.Version)" }

        Write-Host 'Installing (current user, silent)'
        $p = Start-Process -FilePath $setup -ArgumentList '/S' -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "Installer exited with code $($p.ExitCode)" }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    $s = & $OnHost 'status' $TaskName $ApiPort 0 $false ''
    if (-not $s.Installed) { throw 'The installer finished, but Atomic Chat is not in the list of installed programs.' }

    # Interactive logon: the app opens on this user's desktop, also when the task is started over WinRM.
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute $s.Exe -WorkingDirectory (Split-Path $s.Exe)
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Description 'Starts Atomic Chat. Used by atomic-chat.ps1 launch.' -Force | Out-Null

    Write-Host "Installed Atomic Chat $($s.Version) to $(Split-Path $s.Exe) and registered task '$TaskName' for $user."
    Write-Host 'Next: .\atomic-chat.ps1 launch   (or launch <this host> from another computer, after enable-remote)'
}

switch ($Action) {
    'install' { Install-AtomicChat }
    'status' { Show-Status (Invoke-OnHost 'status') }
    'stop' {
        $s = Invoke-OnHost 'stop'
        if ($s.Installed) { Write-Host "Atomic Chat on $($s.Computer): $(if ($s.Running) { 'still running' } else { 'stopped' })" } else { Show-Status $s }
    }
    'launch' {
        $s = Invoke-OnHost 'launch'
        Show-Status $s
        if ($s.Api -eq 'down') { Write-Warning "The app runs, but its API did not answer within $WaitSeconds s. Check Settings -> Local API Server in the app (port $ApiPort, server on)." }
    }
    'enable-remote' {
        if (-not (Test-Admin)) { throw 'Run enable-remote from an admin PowerShell.' }
        # SkipNetworkProfileCheck: without it this fails while any adapter is on a Public network. On Public networks WinRM then accepts only the local subnet.
        Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
        $rule = 'Atomic Chat API'
        Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort $ApiPort -Action Allow -Profile Private, Domain | Out-Null
        Write-Host "WinRM is on, and firewall rule '$rule' allows TCP $ApiPort on private networks."
        Write-Host "On the computer you launch from (admin): .\atomic-chat.ps1 trust $($env:COMPUTERNAME.ToLower()).local"
        Write-Host 'For API access from other computers, turn on Settings -> Local API Server -> Remote access -> Local network in the app.'
    }
    'trust' {
        if (-not (Test-Admin)) { throw 'Run trust from an admin PowerShell.' }
        # The WSMan: drive needs the WinRM service, also on a computer that only sends commands.
        if ((Get-Service WinRM).Status -ne 'Running') { Start-Service WinRM }
        $current = (Get-Item WSMan:\localhost\Client\TrustedHosts).Value
        $list = @($current -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($list -contains '*' -or $list -contains $ComputerName) {
            Write-Host "$ComputerName is already trusted (TrustedHosts: $current)."
        } else {
            Set-Item WSMan:\localhost\Client\TrustedHosts -Value (($list + $ComputerName) -join ',') -Force
            Write-Host "Added $ComputerName to TrustedHosts. Test with: .\atomic-chat.ps1 status $ComputerName"
        }
    }
    'save-credential' {
        $c = if ($Credential) { $Credential } else { Get-Credential -Message "Account on $ComputerName, e.g. $($ComputerName.Split('.')[0])\<user>" }
        if (-not $c) { throw 'No credential given.' }
        # Check it first, so a wrong password is not saved.
        try {
            Invoke-Command -ComputerName $ComputerName -Credential $c -ScriptBlock { whoami } | Out-Null
        } catch {
            throw "$ComputerName did not accept $($c.UserName): $($_.Exception.Message)"
        }
        $c | Export-Clixml -LiteralPath $CredFile
        Write-Host "Saved $($c.UserName) for $ComputerName to $CredFile. Test with: .\atomic-chat.ps1 status $ComputerName"
    }
}

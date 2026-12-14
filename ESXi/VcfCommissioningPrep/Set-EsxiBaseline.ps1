<#
.SYNOPSIS
    Prepares standalone ESXi hosts (no vCenter) to be commissioned in VMware Cloud Foundation (VCF):
    applies the minimum settings and regenerates the certificate so its CN is the host FQDN.
    Tested on ESXi / VCF 9.1.2.

.DESCRIPTION
    For every host (from -HostCsv or -EsxHost), the script:
      1. Connects directly to the ESXi host
      2. Configures NTP (replaces servers, opens firewall, policy "On",
         steps the clock if the offset is large, restarts ntpd to force sync)
      3. Configures DNS: host name + domain name (=> FQDN), DNS servers, search domain
      4. Reduces the Standard vSwitch to ONE uplink (keeps one vmnic, removes the others)
      5. Forces regeneration of the self-signed certificate (/sbin/generate-certificates)
         -> done AFTER the hostname change so the CN = new FQDN
      6. Restarts the Management Agents (services.sh restart)
      7. Reconnects to the host (by FQDN if it resolves, otherwise by the CSV address)
      8. Shows the resulting configuration: NTP, DNS, certificate CN (+ vSwitch uplinks)

    Steps 5 and 6 need SSH (no API exists for them). They use PuTTY's plink.exe:
      - TSM-SSH is started temporarily if it was stopped
      - plink logs in as root with the password (-pw), non-interactive (-batch)
      - the SSH host key is read on first contact and pinned with -hostkey
        (nothing is written to the PuTTY host key cache)
      - TSM-SSH is put back in its original state afterwards
    Use -SkipCertificate to skip steps 5-7 (then run them by hand in PuTTY).

    NOTE: while plink runs, the root password is on its command line, so other
    admins logged on to the same machine could see it in the process list.

.REQUIREMENTS
    - VMware/VCF PowerCLI : Install-Module VCF.PowerCLI   (or VMware.PowerCLI)
    - Windows PowerShell 5.1 or PowerShell 7
    - PuTTY plink.exe, recent version (0.75+ recommended for SHA-256 host key fingerprints) (in PATH, in C:\Program Files\PuTTY, or via -PlinkPath)
      not needed with -SkipCertificate
    - Hosts NOT in lockdown mode (SSH + direct root login must be allowed)
    - Root password must not contain a double quote (") - plink argument passing

.PARAMETER HostCsv
    CSV with columns: Server, FQDN
      Server = IP or name used for the first connection
      FQDN   = target full name (e.g. esx01.lab.local) -> hostname "esx01", domain "lab.local"

.PARAMETER EsxHost
    (instead of -HostCsv) One or more ESXi (IP or name) for a quick test.
.PARAMETER HostFqdn
    Target FQDN for each -EsxHost, same order. Optional if -EsxHost already
    contains FQDNs (then the same name is used).
.PARAMETER PlinkPath
    Full path to plink.exe if it is not found automatically.
.PARAMETER SkipCertificate
    Skip certificate regeneration, Management Agents restart and reconnect (steps 5-7).

.EXAMPLE
    .\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv `
        -NtpServers 'ntp1.lab.local','ntp2.lab.local' `
        -DnsServers '192.168.10.5','192.168.10.6'

.EXAMPLE
    # Test on one host given by IP, without CSV
    .\Set-EsxiBaseline.ps1 -EsxHost 192.168.10.11 -HostFqdn esx01.lab.local `
        -NtpServers ntp1.lab.local -DnsServers 192.168.10.5 -WhatIf

.EXAMPLE
    # Several hosts inline (IP + FQDN in the same order)
    .\Set-EsxiBaseline.ps1 -EsxHost 192.168.10.11,192.168.10.12 `
        -HostFqdn esx01.lab.local,esx02.lab.local -NtpServers ntp1.lab.local -DnsServers 192.168.10.5

.EXAMPLE
    # Dry run: shows what would be changed, changes nothing
    .\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv -NtpServers pool.ntp.org -DnsServers 10.0.0.10 -WhatIf

.EXAMPLE
    # Force the uplink to keep, and a specific vSwitch
    .\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv -NtpServers 10.0.0.1 -DnsServers 10.0.0.10 `
        -VSwitchName vSwitch0 -UplinkToKeep vmnic0

.EXAMPLE
    # NTP / DNS / vSwitch only, certificate done by hand afterwards
    .\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv -NtpServers 10.0.0.1 -DnsServers 10.0.0.10 -SkipCertificate
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Csv')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Csv')][ValidateScript({ Test-Path $_ })][string]$HostCsv,

    [Parameter(Mandatory, ParameterSetName = 'Inline')][Alias('Server')][string[]]$EsxHost,
    [Parameter(ParameterSetName = 'Inline')][Alias('FQDN')][string[]]$HostFqdn,

    [Parameter(Mandatory)][string[]]$NtpServers,
    [Parameter(Mandatory)][string[]]$DnsServers,
    [string[]]$SearchDomains,                       # default = domain part of the FQDN
    [string]$VSwitchName = 'vSwitch0',
    [string]$UplinkToKeep,                          # empty = auto (first active uplink with link up)
    [pscredential]$Credential,
    [string]$PlinkPath,
    [switch]$SkipCertificate,
    [int]$ClockStepThresholdSec = 5,                # step the clock if offset > X seconds
    [int]$ReconnectTimeoutSec = 600,
    [string]$ReportPath = ".\ESXi-Report_$(Get-Date -Format yyyyMMdd_HHmmss).csv",
    [string]$LogPath    = ".\ESXi-Baseline_$(Get-Date -Format yyyyMMdd_HHmmss).log"
)

#region ---------- Prerequisites ----------
$ErrorActionPreference = 'Stop'

if (-not (Get-Command Connect-VIServer -ErrorAction SilentlyContinue)) {
    throw "PowerCLI not found. Install-Module VCF.PowerCLI (or VMware.PowerCLI)."
}

if (-not $SkipCertificate) {
    if (-not $PlinkPath) {
        $plinkCmd = Get-Command plink -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($plinkCmd) { $PlinkPath = $plinkCmd.Path }
        elseif (Test-Path 'C:\Program Files\PuTTY\plink.exe') { $PlinkPath = 'C:\Program Files\PuTTY\plink.exe' }
        elseif (Test-Path 'C:\Program Files (x86)\PuTTY\plink.exe') { $PlinkPath = 'C:\Program Files (x86)\PuTTY\plink.exe' }
    }
    if (-not $PlinkPath -or -not (Test-Path $PlinkPath)) {
        throw "plink.exe not found. Give its path with -PlinkPath, or use -SkipCertificate."
    }
}

if (-not $Credential) {
    $Credential = Get-Credential -UserName 'root' -Message 'ESXi root credentials (same for all hosts)'
}
if (-not $SkipCertificate -and $Credential.GetNetworkCredential().Password.Contains('"')) {
    throw 'The root password contains a double quote ("), which plink cannot receive reliably. Use -SkipCertificate.'
}

# Self-signed certs (and they will change during the run) -> ignore cert validation for this session
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -DefaultVIServerMode Multiple `
    -Scope Session -Confirm:$false -WhatIf:$false | Out-Null

if ($PSCmdlet.ParameterSetName -eq 'Csv') {
    $hosts = @(Import-Csv -Path $HostCsv)
}
else {
    # Inline: -EsxHost (+ optional -HostFqdn, same order/count)
    if ($HostFqdn -and $HostFqdn.Count -ne $EsxHost.Count) {
        throw "-HostFqdn must have the same number of entries as -EsxHost ($($EsxHost.Count))."
    }
    $hosts = for ($i = 0; $i -lt $EsxHost.Count; $i++) {
        $srv = $EsxHost[$i].Trim()
        if ($HostFqdn) { $f = $HostFqdn[$i].Trim() }
        elseif ($srv -as [ipaddress]) { throw "'$srv' is an IP address: give its FQDN with -HostFqdn." }
        else { $f = $srv }   # name given directly = FQDN
        [pscustomobject]@{ Server = $srv; FQDN = $f }
    }
}
foreach ($h in $hosts) {
    if (-not $h.Server -or -not $h.FQDN -or $h.FQDN -notmatch '^[^.]+\..+') {
        throw "Invalid CSV line (Server='$($h.Server)', FQDN='$($h.FQDN)'). FQDN must look like host.domain.tld"
    }
}

Start-Transcript -Path $LogPath -Append | Out-Null
#endregion

#region ---------- Helpers ----------
function Write-Step {
    param([string]$HostName, [string]$Message, [ConsoleColor]$Color = 'Cyan')
    Write-Host ("[{0:HH:mm:ss}] [{1}] {2}" -f (Get-Date), $HostName, $Message) -ForegroundColor $Color
}

function Get-HostClockOffset {
    param($VMHost, $Server)
    $dts = Get-View $VMHost.ExtensionData.ConfigManager.DateTimeSystem -Server $Server
    $t = $dts.QueryDateTime()
    if ($t.Kind -eq [DateTimeKind]::Local) { $t = $t.ToUniversalTime() }
    [pscustomobject]@{
        View      = $dts
        HostUtc   = $t
        OffsetSec = [math]::Round(($t - [DateTime]::UtcNow).TotalSeconds, 1)
    }
}

function Get-RemoteCertificate {
    # Reads the certificate actually served on 443 (what clients see)
    param([string]$ComputerName, [int]$Port = 443)
    $tcp = [System.Net.Sockets.TcpClient]::new()
    $ssl = $null
    try {
        $tcp.Connect($ComputerName, $Port)
        $cb  = [System.Net.Security.RemoteCertificateValidationCallback]{ param($s, $c, $ch, $e) $true }
        $ssl = [System.Net.Security.SslStream]::new($tcp.GetStream(), $false, $cb)
        # Force TLS 1.2: older .NET does not offer it by default and ESXi 7/8 requires it
        $ssl.AuthenticateAsClient($ComputerName, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
        [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($ssl.RemoteCertificate)
    }
    finally {
        if ($ssl) { $ssl.Dispose() }
        $tcp.Dispose()
    }
}

function Invoke-Plink {
    # Runs plink.exe. ErrorActionPreference is lowered locally because Windows PowerShell 5.1
    # turns any stderr line of a native command into a terminating error when it is 'Stop'.
    param([string[]]$Arguments)
    $eap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try   { $out = & $PlinkPath @Arguments 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $eap }
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = @($out) }
}

function Get-PlinkBaseArgs {
    param([pscredential]$Credential, [string]$HostKey)
    $a = @('-ssh', '-batch', '-no-antispoof',
           '-l', $Credential.UserName,
           '-pw', $Credential.GetNetworkCredential().Password)
    if ($HostKey) { $a += @('-hostkey', $HostKey) }
    $a
}

function Get-EsxSshHostKey {
    # First contact. With -batch, plink refuses an unknown (or changed) host key and prints
    # its fingerprint: we read it and pin it with -hostkey for the following calls.
    # Returns '' if the key is already trusted in the PuTTY cache.
    param([string]$Server, [pscredential]$Credential)
    $r = Invoke-Plink -Arguments ((Get-PlinkBaseArgs -Credential $Credential) + @($Server, 'exit'))
    if ($r.ExitCode -eq 0) { return '' }
    $text = $r.Output -join "`n"
    if ($text -match '(SHA256:[A-Za-z0-9+/=]+)') { return $Matches[1] }
    throw "plink could not connect to ${Server}: $text"
}

function Invoke-EsxSsh {
    # Non-interactive SSH command through plink
    param([string]$Server, [pscredential]$Credential, [string]$HostKey, [string]$Command, [switch]$NoThrow)
    $r = Invoke-Plink -Arguments ((Get-PlinkBaseArgs -Credential $Credential -HostKey $HostKey) + @($Server, $Command))
    if ($r.ExitCode -ne 0 -and -not $NoThrow) {
        throw "SSH command failed (exit $($r.ExitCode)): $Command`n$($r.Output -join "`n")"
    }
    $r.Output
}

function Resolve-Target {
    # Prefer the FQDN for reconnection if DNS resolves it, otherwise the CSV address
    param([string]$Fqdn, [string]$Fallback)
    try { [System.Net.Dns]::GetHostAddresses($Fqdn) | Out-Null; $Fqdn } catch { $Fallback }
}
#endregion

$results = [System.Collections.Generic.List[object]]::new()

foreach ($row in $hosts) {
    $server   = $row.Server.Trim()
    $fqdn     = $row.FQDN.Trim().ToLower()
    $short, $domain = $fqdn.Split('.', 2)
    $search   = if ($SearchDomains) { $SearchDomains } else { @($domain) }
    $vi       = $null
    $vmh      = $null
    $sshNeedsStop = $false     # we started TSM-SSH and still have to stop it
    $errors   = [System.Collections.Generic.List[string]]::new()

    Write-Host ""
    Write-Host ("=" * 70) -ForegroundColor DarkGray
    Write-Step $server "Processing -> target FQDN $fqdn" Yellow

    try {
        #region 1. Connect
        $vi  = Connect-VIServer -Server $server -Credential $Credential -ErrorAction Stop
        $vmh = Get-VMHost -Server $vi
        Write-Step $server "Connected ($($vmh.Version) build $($vmh.Build))"
        #endregion

        #region 2. NTP
        if ($PSCmdlet.ShouldProcess($server, "Configure NTP ($($NtpServers -join ', ')) and force sync")) {
            $ntpd = Get-VMHostService -VMHost $vmh -Server $vi | Where-Object Key -eq 'ntpd'

            # Stop ntpd before touching the clock/config
            if ($ntpd.Running) { Stop-VMHostService -HostService $ntpd -Confirm:$false | Out-Null }

            # Replace NTP servers
            $current = @(Get-VMHostNtpServer -VMHost $vmh -Server $vi)
            if ($current.Count) { Remove-VMHostNtpServer -VMHost $vmh -NtpServer $current -Confirm:$false -Server $vi }
            Add-VMHostNtpServer -VMHost $vmh -NtpServer $NtpServers -Server $vi | Out-Null

            # Firewall rule: on ESXi 8/9 the 'NTP Client' ruleset is owned by the ntpd system service
            # and opened automatically when ntpd starts. Changing it fails with
            # "can not enable/disable this ruleset, it is owned by system service" -> left commented.
            # Get-VMHostFirewallException -VMHost $vmh -Name 'NTP Client' -Server $vi |
            #     Set-VMHostFirewallException -Enabled $true | Out-Null

            # Step the clock if far off (ntpd refuses to slew big offsets)
            $clk = Get-HostClockOffset -VMHost $vmh -Server $vi
            if ([math]::Abs($clk.OffsetSec) -gt $ClockStepThresholdSec) {
                Write-Step $server "Clock offset $($clk.OffsetSec)s -> stepping clock to workstation UTC" DarkYellow
                $clk.View.UpdateDateTime([DateTime]::UtcNow)
            }

            # Policy On + start => forced sync
            Set-VMHostService -HostService $ntpd -Policy On -Confirm:$false | Out-Null
            $ntpd = Get-VMHostService -VMHost $vmh -Server $vi | Where-Object Key -eq 'ntpd'
            Start-VMHostService -HostService $ntpd -Confirm:$false | Out-Null
            Write-Step $server "NTP configured, policy On, ntpd restarted" Green
        }
        #endregion

        #region 3. DNS / Hostname / FQDN
        if ($PSCmdlet.ShouldProcess($server, "Set HostName=$short Domain=$domain DNS=$($DnsServers -join ', ')")) {
            $net = Get-VMHostNetwork -VMHost $vmh -Server $vi
            Set-VMHostNetwork -Network $net -HostName $short -DomainName $domain `
                -DnsFromDhcp $false -DnsAddress $DnsServers -SearchDomain $search -Confirm:$false | Out-Null
            Write-Step $server "DNS configured: $short.$domain / $($DnsServers -join ', ')" Green
        }
        #endregion

        #region 4. vSwitch -> single uplink
        $vss     = Get-VirtualSwitch -VMHost $vmh -Standard -Name $VSwitchName -Server $vi
        $uplinks = @($vss.Nic)
        if ($uplinks.Count -le 1) {
            Write-Step $server "$VSwitchName already has $($uplinks.Count) uplink(s): $($uplinks -join ', ')"
        }
        else {
            $teaming = Get-NicTeamingPolicy -VirtualSwitch $vss
            $pnics   = Get-VMHostNetworkAdapter -VMHost $vmh -Physical -Server $vi | Where-Object Name -in $uplinks

            if ($UplinkToKeep) {
                if ($UplinkToKeep -notin $uplinks) { throw "$UplinkToKeep is not an uplink of $VSwitchName ($($uplinks -join ', '))" }
                $keep = $UplinkToKeep
            }
            else {
                # Prefer: active NIC with link up > standby with link up > any
                $ordered = @(@($teaming.ActiveNic) + @($teaming.StandbyNic) + $uplinks | Where-Object { $_ } | Select-Object -Unique)
                $keep = $ordered | Where-Object { ($pnics | Where-Object Name -eq $_).BitRatePerSec -gt 0 } | Select-Object -First 1
                if (-not $keep) { $keep = $ordered[0] }
            }
            $remove = $uplinks | Where-Object { $_ -ne $keep }

            if ($PSCmdlet.ShouldProcess("$server/$VSwitchName", "Keep $keep, remove $($remove -join ', ')")) {
                # Port groups overriding the failover order could reference a removed NIC -> inherit from vSwitch
                foreach ($pg in Get-VirtualPortGroup -VirtualSwitch $vss -Standard) {
                    $pgPol = Get-NicTeamingPolicy -VirtualPortGroup $pg
                    if (-not $pgPol.IsFailoverOrderInherited) {
                        Set-NicTeamingPolicy -VirtualPortGroupPolicy $pgPol -InheritFailoverOrder $true | Out-Null
                        Write-Step $server "Port group '$($pg.Name)': failover order now inherited" DarkYellow
                    }
                }
                # Make sure the kept NIC is active first (traffic moves before removal)
                Set-NicTeamingPolicy -VirtualSwitchPolicy $teaming -MakeNicActive $keep | Out-Null

                $toRemove = $pnics | Where-Object Name -in $remove
                Remove-VirtualSwitchPhysicalNetworkAdapter -VMHostNetworkAdapter $toRemove -Confirm:$false
                Write-Step $server "$VSwitchName now uses only $keep (removed: $($remove -join ', '))" Green
            }
        }
        #endregion

        #region 5-6. Certificate regeneration + Management Agents restart (SSH via plink)
        if ($SkipCertificate) {
            Write-Step $server "Certificate regeneration / agents restart skipped (-SkipCertificate)" DarkYellow
        }
        elseif ($PSCmdlet.ShouldProcess($server, "Regenerate certificate (CN=$fqdn) and restart Management Agents")) {
            $sshSvc = Get-VMHostService -VMHost $vmh -Server $vi | Where-Object Key -eq 'TSM-SSH'
            if (-not $sshSvc.Running) {
                Start-VMHostService -HostService $sshSvc -Confirm:$false | Out-Null
                $sshNeedsStop = $true
                Write-Step $server "SSH temporarily started"
                Start-Sleep -Seconds 3
            }

            $hostKey = Get-EsxSshHostKey -Server $server -Credential $Credential
            if ($hostKey) { Write-Step $server "SSH host key pinned for this run: $hostKey" }

            $ssh = @{ Server = $server; Credential = $Credential; HostKey = $hostKey }
            Invoke-EsxSsh @ssh -Command 'echo ok' | Out-Null   # connectivity test

            # Backup current cert (in /tmp: kept until next reboot) + regenerate
            Invoke-EsxSsh @ssh -Command 'mkdir -p /tmp/certbak && cp -f /etc/vmware/ssl/rui.crt /etc/vmware/ssl/rui.key /tmp/certbak/ 2>/dev/null; echo ok' | Out-Null
            Invoke-EsxSsh @ssh -Command '/sbin/generate-certificates' | Out-Null
            Write-Step $server "Certificate regenerated (backup in /tmp/certbak)" Green

            # Restart Management Agents in background (the API session will drop)
            Invoke-EsxSsh @ssh -NoThrow -Command 'nohup /sbin/services.sh restart > /var/log/services-restart.log 2>&1 &' | Out-Null
            Write-Step $server "Management Agents restart launched (services.sh restart)" Green
            #endregion

            #region 7. Reconnect
            Disconnect-VIServer -Server $vi -Force -Confirm:$false -ErrorAction SilentlyContinue
            $vi = $null
            $target = Resolve-Target -Fqdn $fqdn -Fallback $server
            Write-Step $server "Waiting for agents, then reconnecting to $target ..."
            Start-Sleep -Seconds 60

            $deadline = (Get-Date).AddSeconds($ReconnectTimeoutSec)
            while (-not $vi -and (Get-Date) -lt $deadline) {
                try {
                    $vi  = Connect-VIServer -Server $target -Credential $Credential -ErrorAction Stop
                    $vmh = Get-VMHost -Server $vi -ErrorAction Stop
                }
                catch {
                    $vi = $null
                    Start-Sleep -Seconds 15
                }
            }
            if (-not $vi) { throw "Could not reconnect to $target within $ReconnectTimeoutSec s" }
            Write-Step $server "Reconnected to $target" Green
        }
        #endregion
    }
    catch {
        $errors.Add($_.Exception.Message)
        Write-Step $server "ERROR: $($_.Exception.Message)" Red
    }
    finally {
        # Put SSH back in its original state, even after an error
        if ($sshNeedsStop) {
            try {
                if (-not $vi) {
                    $vi  = Connect-VIServer -Server $server -Credential $Credential -ErrorAction Stop
                    $vmh = Get-VMHost -Server $vi
                }
                $sshSvc = Get-VMHostService -VMHost $vmh -Server $vi | Where-Object Key -eq 'TSM-SSH'
                Stop-VMHostService -HostService $sshSvc -Confirm:$false | Out-Null
                $sshNeedsStop = $false
                Write-Step $server "SSH stopped again (original state)"
            }
            catch {
                $errors.Add("SSH (TSM-SSH) was left running - stop it manually")
                Write-Step $server "WARNING: could not stop SSH again: $($_.Exception.Message)" Red
            }
        }
    }

    #region 8. Report
    try {
        if (-not $vi) {
            $vi  = Connect-VIServer -Server $server -Credential $Credential -ErrorAction Stop
            $vmh = Get-VMHost -Server $vi
        }
        $target = $vi.Name
        $net    = Get-VMHostNetwork -VMHost $vmh -Server $vi
        $ntpSrv = Get-VMHostNtpServer -VMHost $vmh -Server $vi
        $ntpd   = Get-VMHostService -VMHost $vmh -Server $vi | Where-Object Key -eq 'ntpd'
        $clk    = Get-HostClockOffset -VMHost $vmh -Server $vi
        $vssNow = Get-VirtualSwitch -VMHost $vmh -Standard -Name $VSwitchName -Server $vi -ErrorAction SilentlyContinue

        # Certificate: live one on 443, fallback to the API
        $certCN = $certSAN = $certNotAfter = $certIssuer = $null
        try {
            $cert = Get-RemoteCertificate -ComputerName $target
            $certCN       = $cert.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
            $certNotAfter = $cert.NotAfter
            $certIssuer   = $cert.Issuer
            $san = $cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' }
            if ($san) { $certSAN = $san.Format($false) }
        }
        catch {
            $ci = (Get-View $vmh.ExtensionData.ConfigManager.CertificateManager -Server $vi).CertificateInfo
            if ($ci.Subject -match '(?:^|[,/]\s*)CN=([^,/]+)') { $certCN = $Matches[1].Trim() }
            $certNotAfter = $ci.NotAfter
            $certIssuer   = $ci.Issuer
        }

        $results.Add([pscustomobject]@{
            Server        = $server
            ConnectedVia  = $target
            HostName      = $net.HostName
            DomainName    = $net.DomainName
            FQDN          = "$($net.HostName).$($net.DomainName)"
            DnsServers    = ($net.DnsAddress -join ', ')
            SearchDomain  = ($net.SearchDomain -join ', ')
            NtpServers    = ($ntpSrv -join ', ')
            NtpdRunning   = $ntpd.Running
            NtpdPolicy    = $ntpd.Policy
            ClockOffsetS  = $clk.OffsetSec
            vSwitch       = $VSwitchName
            Uplinks       = ($vssNow.Nic -join ', ')
            CertCN        = $certCN
            CertSAN       = $certSAN
            CertNotAfter  = $certNotAfter
            CertIssuer    = $certIssuer
            CN_Matches    = ($certCN -eq $fqdn)
            Errors        = ($errors -join ' | ')
        })
    }
    catch {
        $errors.Add("Report: $($_.Exception.Message)")
        $results.Add([pscustomobject]@{ Server = $server; FQDN = $fqdn; Errors = ($errors -join ' | ') })
        Write-Step $server "ERROR (report): $($_.Exception.Message)" Red
    }
    finally {
        if ($vi) { Disconnect-VIServer -Server $vi -Force -Confirm:$false -ErrorAction SilentlyContinue }
    }
    #endregion
}

#region ---------- Final display ----------
Write-Host ""
Write-Host ("=" * 70) -ForegroundColor DarkGray
Write-Host " RESULT" -ForegroundColor Yellow
Write-Host ("=" * 70) -ForegroundColor DarkGray

Write-Host "`n--- NTP ---" -ForegroundColor Cyan
$results | Format-Table Server, NtpServers, NtpdRunning, NtpdPolicy, ClockOffsetS -AutoSize | Out-Host

Write-Host "--- DNS ---" -ForegroundColor Cyan
$results | Format-Table Server, FQDN, DnsServers, SearchDomain -AutoSize | Out-Host

Write-Host "--- Certificate ---" -ForegroundColor Cyan
$results | Format-Table Server, CertCN, CN_Matches, CertNotAfter, CertSAN -AutoSize | Out-Host

Write-Host "--- vSwitch ---" -ForegroundColor Cyan
$results | Format-Table Server, vSwitch, Uplinks -AutoSize | Out-Host

$failed = $results | Where-Object { $_.Errors }
if ($failed) {
    Write-Host "--- Errors ---" -ForegroundColor Red
    $failed | Format-Table Server, Errors -AutoSize -Wrap | Out-Host
}

$results | Export-Csv -Path $ReportPath -NoTypeInformation -Encoding UTF8
Write-Host "Report: $ReportPath   |   Log: $LogPath" -ForegroundColor Green
Stop-Transcript | Out-Null
#endregion
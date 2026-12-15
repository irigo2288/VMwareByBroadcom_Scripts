<#
.SYNOPSIS
    Prepares standalone ESXi hosts (no vCenter) to be commissioned in VMware Cloud Foundation (VCF):
    applies the minimum settings and regenerates the certificate so its CN is the host FQDN.

.DESCRIPTION
    Supported targets:
      - VCF 5.2.x : ESXi 8.0 Update 3 (the ESXi build listed in the VCF 5.2.x release notes)
      - VCF 9.x   : ESXi 9.x (tested on 9.1.2)

    For every host (from -HostCsv or -EsxHost), the script:
      1. Connects directly to the ESXi host (and warns if its version is not 8.0 U3 or 9.x)
      2. Configures NTP (replaces servers, policy "On", steps the clock if the offset is large,
         restarts ntpd to force sync)
      3. Configures DNS: host name + domain name (=> FQDN), DNS servers, search domain
      4. Reduces the Standard vSwitch to ONE uplink (keeps one vmnic, removes the others)
      5. Forces regeneration of the self-signed certificate (/sbin/generate-certificates)
         -> done AFTER the hostname change so the CN = new FQDN
      6. Restarts the Management Agents (services.sh restart)
      7. Reconnects to the host (by FQDN if it resolves, otherwise by the CSV address)
      8. Shows the resulting configuration: NTP, DNS, certificate CN (+ vSwitch uplinks)

    Steps 5 and 6 need SSH (no API exists for them). They use the Posh-SSH module:
      - TSM-SSH is started temporarily if it was stopped
      - the root credential is handed to Posh-SSH as a PSCredential object: the password
        never appears on a command line or in the process list
      - the SSH host key is accepted on first contact into an IN-MEMORY known-host store
        (nothing is written to ~/.poshssh/hosts.json); its fingerprint is shown in the log
        and in the report so it can be checked against the host console
      - TSM-SSH is put back in its original state afterwards
    Use -SkipCertificate to skip steps 5-7 (then run them by hand over SSH).

.PARAMETER HostCsv
    CSV with columns: Server, FQDN
      Server = IP or name used for the first connection
      FQDN   = target full name (e.g. esx01.lab.local) -> hostname "esx01", domain "lab.local"
.PARAMETER EsxHost
    (instead of -HostCsv) One or more ESXi (IP or name) for a quick test.
.PARAMETER HostFqdn
    Target FQDN for each -EsxHost, same order. Optional if -EsxHost already
    contains FQDNs (then the same name is used).
.PARAMETER NtpServers
    NTP servers (replace the current ones).
.PARAMETER DnsServers
    DNS servers (static, DHCP DNS is turned off).
.PARAMETER SearchDomains
    DNS search domains. Default: the domain part of the FQDN.
.PARAMETER VSwitchName
    Standard vSwitch to reduce to a single uplink. Default: vSwitch0.
.PARAMETER UplinkToKeep
    vmnic to keep on the vSwitch. Default: first active uplink with link up.
.PARAMETER Credential
    Root credential, the same for all hosts. Prompted for if not given.
.PARAMETER SkipCertificate
    Skip certificate regeneration, Management Agents restart and reconnect (steps 5-7).
    Posh-SSH is then not needed.
.PARAMETER SshTimeoutSec
    Timeout for each SSH command (default 120 s).
.PARAMETER ClockStepThresholdSec
    Step the host clock when its offset is larger than this (default 5 s).
.PARAMETER ReconnectTimeoutSec
    How long to wait for the host after the Management Agents restart (default 600 s).
.PARAMETER ReportPath
    CSV report path.
.PARAMETER LogPath
    Transcript log path.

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

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.1.1
    Changelog:
      1.1.1 (2026-12-15) - Documentation: author, version and changelog added. No code change.
      1.1.0 (2026-12-14) - SSH steps use Posh-SSH (PSCredential, in-memory known-host store)
                           instead of plink -pw; VCF 5.2 / ESXi 8.0 U3 target; help header fixed.
      1.0.0 (2026-12-14) - First version: NTP, DNS / FQDN, single vSwitch uplink, certificate
                           regenerated with CN = FQDN, Management Agents restart, CSV report.

    Requirements:
      - VMware/VCF PowerCLI : Install-Module VCF.PowerCLI   (or VMware.PowerCLI 13.x)
      - Windows PowerShell 5.1 or PowerShell 7
      - Posh-SSH 3.0 or later : Install-Module Posh-SSH -Scope CurrentUser
        (3.2+ recommended for recent SSH algorithms; not needed with -SkipCertificate)
      - Hosts NOT in lockdown mode (SSH + direct root login must be allowed)
    VCF 5.2: SSH is not a commissioning prerequisite (SDDC Manager turns it on and off
    itself), so leaving TSM-SSH in its original state is correct for 5.2 and 9.x.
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
    [switch]$SkipCertificate,
    [int]$SshTimeoutSec = 120,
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
    # Posh-SSH 3.0+ is needed for the in-memory known-host store (-KnownHost)
    $poshSsh = Get-Module -ListAvailable -Name Posh-SSH |
        Where-Object { $_.Version -ge [version]'3.0' } |
        Sort-Object Version -Descending | Select-Object -First 1
    if (-not $poshSsh) {
        throw "Posh-SSH 3.0 or later not found. Install-Module Posh-SSH -Scope CurrentUser, or use -SkipCertificate."
    }
    Import-Module $poshSsh -ErrorAction Stop
}

if (-not $Credential) {
    $Credential = Get-Credential -UserName 'root' -Message 'ESXi root credentials (same for all hosts)'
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

function Open-EsxSsh {
    # Opens a Posh-SSH session. The credential stays a PSCredential (never on a command line).
    # The host key is accepted on first contact into an in-memory store only (nothing on disk).
    param([string]$Server, [pscredential]$Credential, [int]$TimeoutSec)
    $knownHosts = New-SSHMemoryKnownHost
    $session = New-SSHSession -ComputerName $Server -Credential $Credential -KnownHost $knownHosts `
        -AcceptKey -ConnectionTimeout $TimeoutSec -ErrorAction Stop -WarningAction SilentlyContinue
    $key = @(Get-SSHTrustedHost -KnownHostStore $knownHosts -ErrorAction SilentlyContinue) | Select-Object -First 1
    [pscustomobject]@{
        Session     = $session
        # Record shape differs between Posh-SSH versions: keep only key type + fingerprint values
        Fingerprint = if ($key) {
            (@($key.PSObject.Properties | Where-Object Name -match 'KeyName|Finger' | ForEach-Object Value) -join ' ').Trim()
        } else { $null }
    }
}

function Invoke-EsxSsh {
    # Runs one command over an open Posh-SSH session
    param($Session, [string]$Command, [int]$TimeoutSec = 120, [switch]$NoThrow)
    $r = Invoke-SSHCommand -SSHSession $Session -Command $Command -TimeOut $TimeoutSec -ErrorAction Stop
    if ($r.ExitStatus -ne 0 -and -not $NoThrow) {
        throw "SSH command failed (exit $($r.ExitStatus)): $Command`n$((@($r.Output) + @($r.Error)) -join "`n")"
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
    $sshFingerprint = $null
    $errors   = [System.Collections.Generic.List[string]]::new()

    Write-Host ""
    Write-Host ("=" * 70) -ForegroundColor DarkGray
    Write-Step $server "Processing -> target FQDN $fqdn" Yellow

    try {
        #region 1. Connect
        $vi  = Connect-VIServer -Server $server -Credential $Credential -ErrorAction Stop
        $vmh = Get-VMHost -Server $vi
        Write-Step $server "Connected ($($vmh.Version) build $($vmh.Build))"
        # VCF 5.2.x = ESXi 8.0 U3, VCF 9.x = ESXi 9.x. Anything else is only a warning.
        $ver = [version]$vmh.Version
        if ($ver -lt [version]'8.0.3') {
            Write-Step $server "WARNING: ESXi $($vmh.Version) is older than 8.0 U3, not supported by VCF 5.2 / 9.x. Check the VCF release notes (BOM)." Red
        }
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

        #region 5-6. Certificate regeneration + Management Agents restart (SSH via Posh-SSH)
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

            $ssh = Open-EsxSsh -Server $server -Credential $Credential -TimeoutSec 30
            $sshFingerprint = $ssh.Fingerprint
            Write-Step $server "SSH connected, host key accepted for this run only: $sshFingerprint"
            try {
                # Backup current cert (in /tmp: kept until next reboot) + regenerate
                Invoke-EsxSsh -Session $ssh.Session -TimeoutSec $SshTimeoutSec `
                    -Command 'mkdir -p /tmp/certbak && cp -f /etc/vmware/ssl/rui.crt /etc/vmware/ssl/rui.key /tmp/certbak/ 2>/dev/null; echo ok' | Out-Null
                Invoke-EsxSsh -Session $ssh.Session -TimeoutSec $SshTimeoutSec -Command '/sbin/generate-certificates' | Out-Null
                Write-Step $server "Certificate regenerated (backup in /tmp/certbak)" Green

                # Restart Management Agents in background (the API session will drop).
                # stdin/stdout/stderr are detached so the SSH channel closes at once.
                try {
                    Invoke-EsxSsh -Session $ssh.Session -TimeoutSec 30 -NoThrow `
                        -Command 'nohup /sbin/services.sh restart < /dev/null > /var/log/services-restart.log 2>&1 &' | Out-Null
                }
                catch { Write-Verbose "services.sh launch: $($_.Exception.Message)" }   # session may drop, expected
                Write-Step $server "Management Agents restart launched (services.sh restart)" Green
            }
            finally {
                Remove-SSHSession -SSHSession $ssh.Session -ErrorAction SilentlyContinue | Out-Null
            }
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
            EsxiVersion   = "$($vmh.Version) build $($vmh.Build)"
            SshHostKey    = $sshFingerprint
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
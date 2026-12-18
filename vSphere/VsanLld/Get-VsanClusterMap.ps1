<#
.SYNOPSIS
    Collects the vSAN design of the clusters managed by a vCenter: architecture (ESA / OSA),
    mode (standard, stretched, 2-node, storage cluster), witness, fault domains, enabled
    features, disks (ESA storage pool / OSA disk groups), vSAN network, capacity and storage
    policies in use. Exports CSV reports for New-VsanLldDiagram.ps1.

.DESCRIPTION
    Supported targets:
      - VCF 5.2.x : vCenter 8.0 U3 / ESXi 8.0 U3
      - VCF 9.x   : vCenter 9.x / ESXi 9.x

    Read-only: the script only uses Get calls (vSphere API, vSAN management API, esxcli
    "list" commands, SPBM). It changes nothing on vCenter or on the hosts.

    Scope: every vSAN cluster of the vCenter (default) or the clusters given with
    -ClusterName. Clusters without vSAN are skipped (many platforms have none), except the
    compute-only clusters that mount the vSAN datastore of another cluster (vSAN HCI Mesh /
    datastore sharing): they are collected with Mode "Compute only" (hosts and vSAN network,
    no disk), and the RemoteDatastores / RemoteClients columns link client and server.

    For every vSAN cluster:
      1. Cluster configuration (vSAN management API, VsanClusterGetConfig): ESA or OSA,
         deduplication, compression, encryption at rest (KMS), data-in-transit encryption,
         file service, vSAN storage cluster (vSAN Max)
      2. Witness (VSANVcGetWitnessHosts): stretched cluster or 2-node, preferred fault domain
      3. Per host: vendor, model, serial, ESXi version, fault domain, connection state
      4. Per host: vSAN disks
           OSA : disk groups (cache disk + capacity disks) from the host vSAN configuration
           ESA : storage pool disks (esxcli vsan storagepool list)
      5. Per host: VMkernel adapters with their services (Management, vMotion, vSAN,
         vSAN witness...), MTU, active / standby vmnics, link speed and the CDP / LLDP
         switch seen behind each active vmnic
      6. Capacity of the vSAN datastore (VsanQuerySpaceUsage): total, free, efficiency ratio
         and, for each storage policy in use, the what-if capacity computed by vCenter
      7. Storage policies in use (VM home of the VMs on the vSAN datastore) with their rules
      8. vSAN capacity thresholds (warning / error, the ones of the vSAN capacity view) and the
         last vSAN Skyline health results (read from the vCenter cache: no test is run)

    Six CSV files are written (";" delimiter, UTF-8):
      <prefix>-VsanClusters.csv  one row per vSAN cluster
      <prefix>-VsanHosts.csv     one row per host (and one per witness host)
      <prefix>-VsanDisks.csv     one row per vSAN disk
      <prefix>-VsanNetwork.csv   one row per host VMkernel adapter
      <prefix>-VsanPolicies.csv  one row per storage policy in use
      <prefix>-VsanHealth.csv    one row per vSAN health test (last cached result)

.PARAMETER vCenterServer
    FQDN or IP of the vCenter server. Not needed if already connected
    (the current default connection is then used).

.PARAMETER Credential
    vCenter account (read-only is enough). When not given and no session is open, the script
    asks for it in the console (Read-Host, never a login window).

.PARAMETER ClusterName
    Limit the scope to these clusters (wildcards accepted).

.PARAMETER OutputFolder
    Folder for the CSV files. Default: current folder. Created if missing.

.PARAMETER FilePrefix
    File name prefix. Default: VsanClusterMap-<yyyyMMdd-HHmmss>.

.PARAMETER NoPolicyScan
    Skip the storage policies in use (reading the policy of every VM can take a few minutes
    on large clusters). The capacity views of the diagram then use the vSAN default rules.

.PARAMETER SkipCertificateCheck
    Accept an untrusted vCenter certificate (PowerCLI InvalidCertificateAction Ignore, for this
    PowerShell session only). Lab use.

.PARAMETER NoEsxcli
    Do not call esxcli on the hosts. ESA disks are then not listed (OSA disk groups are
    still read from the vSphere API).

.EXAMPLE
    .\Get-VsanClusterMap.ps1 -vCenterServer vcenter.example.local

    Every vSAN cluster of the vCenter.

.EXAMPLE
    .\Get-VsanClusterMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01" -OutputFolder C:\Reports -FilePrefix wld01
    .\New-VsanLldDiagram.ps1 -InputPath C:\Reports\wld01

    Collect one cluster, then draw its vSAN LLD (HTML + draw.io).

.EXAMPLE
    .\Get-VsanClusterMap.ps1 -ClusterName "robo*" -NoPolicyScan

    Clusters whose name starts with robo, reusing an existing Connect-VIServer session,
    without the storage policy scan.

.EXAMPLE
    .\Get-VsanClusterMap.ps1 -vCenterServer vc-lab.example.local -SkipCertificateCheck

    Lab vCenter with a self-signed certificate.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.2.0
    Changelog:
      1.2.0 (2026-12-18) - Remote vSAN datastores (HCI Mesh / datastore sharing): compute-only
                           clusters that mount the vSAN datastore of another cluster are collected
                           (Mode "Compute only"), new RemoteDatastores ("datastore@server cluster")
                           and RemoteClients columns. The local vSAN datastore of a cluster is
                           now found by its vSAN UUID (a cluster can also mount remote ones).
      1.1.0 (2026-12-17) - vSAN capacity thresholds (warning / error of the vSAN capacity view:
                           WarningThresholdGB, ErrorThresholdGB, CustomThreshold columns) and
                           last cached vSAN health results (OverallHealth column, VsanHealth.csv).
      1.0.3 (2026-12-17) - Fix: "Index operation failed" on a VMkernel adapter whose port group has
                           no active uplink in its teaming (empty NIC order).
      1.0.2 (2026-12-17) - The vCenter account is asked with Read-Host in the console: the Windows
                           login dialog of Get-Credential could open hidden behind other windows.
      1.0.1 (2026-12-17) - -Credential, or the vCenter account is asked in the console (no login
                           window with Connect-VIServer on PowerShell 7). -SkipCertificateCheck.
      1.0.0 (2026-12-17) - First version: vSAN cluster configuration, witness, hosts, disks
                           (ESA storage pool / OSA disk groups), vSAN network, capacity and
                           storage policies in use, CSV export.

    Requires PowerCLI (VCF.PowerCLI or VMware.PowerCLI, with the VMware.VimAutomation.Storage
    module for Get-VsanView and the SPBM cmdlets), Windows PowerShell 5.1 or PowerShell 7+.
    A read-only vCenter account is enough (plus "Profile-driven storage view" for SPBM).
    Every vSAN API call is wrapped: when one fails, the related columns stay empty and a
    warning is shown, the rest of the collection goes on.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$vCenterServer,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.PSCredential]$Credential,

    [Parameter(Mandatory = $false)]
    [string[]]$ClusterName,

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder = ".",

    [Parameter(Mandatory = $false)]
    [string]$FilePrefix = "VsanClusterMap-$(Get-Date -Format 'yyyyMMdd-HHmmss')",

    [Parameter(Mandatory = $false)]
    [switch]$NoPolicyScan,

    [Parameter(Mandatory = $false)]
    [switch]$NoEsxcli,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCertificateCheck
)

#region --- Helper Functions ---

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $color = switch ($Level) {
        "INFO"    { "Cyan" }
        "SUCCESS" { "Green" }
        "WARN"    { "Yellow" }
        "ERROR"   { "Red" }
        default   { "White" }
    }
    Write-Host "[$timestamp][$Level] $Message" -ForegroundColor $color
}

# First non-empty property among several names (API objects differ between releases)
function Get-Prop {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    foreach ($n in $Names) {
        $p = $Object.PSObject.Properties[$n]
        if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne "") { return $p.Value }
    }
    return $null
}

function ConvertTo-YesNo {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq "") { return "" }
    if ($Value -eq $true -or "$Value" -eq "True") { return "Yes" }
    return "No"
}

# Size in GB of a SCSI disk (HostScsiDisk / ScsiLun)
function Get-DiskGb {
    param($Disk)
    if ($Disk -and $Disk.Capacity -and $Disk.Capacity.Block) {
        return [math]::Round(([double]$Disk.Capacity.Block * [double]$Disk.Capacity.BlockSize) / 1e9, 1)
    }
    return ""
}

# Readable protection of a storage policy, from its vSAN rules
function Get-PolicyProtection {
    param([hashtable]$Rules)
    $ftt    = if ($Rules.ContainsKey('VSAN.hostFailuresToTolerate')) { [int]$Rules['VSAN.hostFailuresToTolerate'] } else { 1 }
    $method = "$($Rules['VSAN.replicaPreference'])"
    $sftt   = if ($Rules.ContainsKey('VSAN.subFailuresToTolerate')) { [int]$Rules['VSAN.subFailuresToTolerate'] } else { -1 }
    $locality = "$($Rules['VSAN.locality'])"
    $erasure = $method -match 'RAID-5/6|Erasure|Capacity'
    $raidOf = { param([int]$F, [bool]$Ec) if ($F -le 0) { "no protection" } elseif ($Ec) { if ($F -eq 1) { "RAID-5" } else { "RAID-6" } } else { "RAID-1 FTT$F" } }
    if ($sftt -ge 0 -or $locality) {
        # Stretched cluster: hostFailuresToTolerate = site mirroring, subFailuresToTolerate = local protection
        $site = if ($locality -and $locality -notmatch 'None') { "no site mirroring ($locality)" } elseif ($ftt -ge 1) { "site mirroring" } else { "no site mirroring" }
        $local = & $raidOf ([math]::Max($sftt, 0)) $erasure
        return [PSCustomObject]@{ Text = "Stretched, $site + local $local"; Stretched = ($site -eq "site mirroring"); Local = $local }
    }
    $txt = & $raidOf $ftt $erasure
    return [PSCustomObject]@{ Text = $txt; Stretched = $false; Local = $txt }
}

# Connect-VIServer with -Credential, or with an account asked in the console
# (Connect-VIServer shows no login window on PowerShell 7)
function Connect-VCenter {
    param([string]$Name)
    if (-not $Credential) {
        # Console prompt, never the Windows login dialog (it can open behind the other windows)
        # A pasted command can end with a line break that answers the first question: ask again
        $user = ""
        for ($try = 1; $try -le 3 -and -not $user.Trim(); $try++) { $user = "$(Read-Host "vCenter account for $Name (e.g. administrator@vsphere.local)")" }
        if (-not $user.Trim()) { throw "no account given" }
        $user = $user.Trim()
        $pass = Read-Host "Password for $user" -AsSecureString
        $script:Credential = New-Object System.Management.Automation.PSCredential($user, $pass)
    }
    if (-not $Credential) { throw "no credential given" }
    return Connect-VIServer -Server $Name -Credential $Credential -ErrorAction Stop
}

function Get-VsanApi {
    param([string]$Id)
    try { return Get-VsanView -Server $server -Id $Id -ErrorAction Stop } catch { Write-Log "vSAN API $Id not reachable: $($_.Exception.Message)" "WARN"; return $null }
}

#endregion

#region --- vCenter Connection ---

if ($SkipCertificateCheck) {
    Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false | Out-Null
}

if (-not $global:DefaultVIServer -or $global:DefaultVIServer.IsConnected -eq $false) {
    if (-not $vCenterServer) {
        $vCenterServer = Read-Host "Enter vCenter Server FQDN/IP"
    }
    Write-Log "Connecting to vCenter: $vCenterServer"
    try {
        $server = Connect-VCenter $vCenterServer
        Write-Log "Connected to $vCenterServer" "SUCCESS"
    } catch {
        Write-Log "Failed to connect to vCenter: $_" "ERROR"
        exit 1
    }
} elseif ($vCenterServer -and $global:DefaultVIServer.Name -ne $vCenterServer) {
    $server = $global:DefaultVIServers | Where-Object { $_.Name -eq $vCenterServer -and $_.IsConnected } | Select-Object -First 1
    if (-not $server) {
        Write-Log "Connecting to vCenter: $vCenterServer"
        try {
            $server = Connect-VCenter $vCenterServer
            Write-Log "Connected to $vCenterServer" "SUCCESS"
        } catch {
            Write-Log "Failed to connect to vCenter: $_" "ERROR"
            exit 1
        }
    }
} else {
    $server = $global:DefaultVIServer
    Write-Log "Already connected to: $($server.Name)" "INFO"
}

if (-not (Get-Command Get-VsanView -ErrorAction SilentlyContinue)) {
    Write-Log "Get-VsanView not found: install VCF.PowerCLI (or VMware.PowerCLI with VMware.VimAutomation.Storage)." "ERROR"
    exit 1
}

#endregion

#region --- Scope ---

try {
    $clusters = if ($ClusterName) { Get-Cluster -Server $server -Name $ClusterName -ErrorAction Stop } else { Get-Cluster -Server $server }
} catch {
    Write-Log "Scope error: $_" "ERROR"
    exit 1
}
$clusters = @($clusters | Sort-Object Name -Unique)

# vSAN datastores per cluster: local (URL holds the cluster vSAN UUID) or remote (HCI Mesh /
# datastore sharing: the vSAN datastore of another cluster, mounted by this one)
$uuidOf = { param($Cl) ("$($Cl.ExtensionData.ConfigurationEx.VsanConfigInfo.DefaultConfig.Uuid)" -replace '-', '').ToLower() }
$dsUuidOf = { param($Ds) if ("$($Ds.ExtensionData.Summary.Url)" -match 'vsan:([0-9a-fA-F-]+)') { ($Matches[1] -replace '-', '').ToLower() } else { "" } }
$ownerByUuid = @{}
foreach ($x in @(Get-Cluster -Server $server -ErrorAction SilentlyContinue)) { $u = & $uuidOf $x; if ($u) { $ownerByUuid[$u] = $x.Name } }
$dsByCluster = @{}
foreach ($cl in $clusters) {
    $own = & $uuidOf $cl
    $all = @(Get-Datastore -Server $server -RelatedObject $cl -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq 'vsan' })
    $local = $null; $remote = @()
    foreach ($ds in $all) {
        $du = & $dsUuidOf $ds
        if ($own -and $du -eq $own) { $local = $ds }
        elseif ($du -and $ownerByUuid.ContainsKey($du) -and $ownerByUuid[$du] -ne $cl.Name) { $remote += [PSCustomObject]@{ Ds = $ds; Owner = $ownerByUuid[$du] } }
        elseif (-not $du -and -not $local -and $cl.ExtensionData.ConfigurationEx.VsanConfigInfo.Enabled) { $local = $ds }
        else { $remote += [PSCustomObject]@{ Ds = $ds; Owner = "" } }
    }
    # Older builds: no UUID in the URL, one vSAN datastore on a vSAN cluster = its own
    if (-not $local -and $cl.ExtensionData.ConfigurationEx.VsanConfigInfo.Enabled -and $remote.Count -eq 1 -and -not $remote[0].Owner -and -not $own) { $local = $remote[0].Ds; $remote = @() }
    $dsByCluster[$cl.Name] = [PSCustomObject]@{ Local = $local; Remote = @($remote) }
}
$vsanClusters = @($clusters | Where-Object { $_.ExtensionData.ConfigurationEx.VsanConfigInfo.Enabled -or @($dsByCluster[$_.Name].Remote).Count })
$noVsan = $clusters.Count - $vsanClusters.Count
if ($noVsan -gt 0) { Write-Log "$noVsan cluster(s) without vSAN skipped." "INFO" }
if ($vsanClusters.Count -eq 0) {
    Write-Log "No vSAN cluster in the requested scope: nothing to collect." "WARN"
    exit 0
}
Write-Log "$($vsanClusters.Count) vSAN cluster(s) in scope on $($server.Name)"

$configSystem  = Get-VsanApi "VsanVcClusterConfigSystem-vsan-cluster-config-system"
$spaceSystem   = Get-VsanApi "VsanSpaceReportSystem-vsan-cluster-space-report-system"
$healthSystem  = Get-VsanApi "vsan-cluster-health-system"
$stretchSystem = Get-VsanApi "VsanVcStretchedClusterSystem-vsan-stretched-cluster-system"

$dvpgByKey = @{}
try {
    foreach ($pg in (Get-View -Server $server -ViewType DistributedVirtualPortgroup -Property Name, Key, Config -ErrorAction Stop)) { $dvpgByKey[$pg.Key] = $pg }
} catch {
    Write-Log "Cannot read the distributed port groups: $_" "WARN"
}

#endregion

#region --- Collection ---

$clusterReport = [System.Collections.Generic.List[PSCustomObject]]::new()
$hostReport    = [System.Collections.Generic.List[PSCustomObject]]::new()
$diskReport    = [System.Collections.Generic.List[PSCustomObject]]::new()
$netReport     = [System.Collections.Generic.List[PSCustomObject]]::new()
$policyReport  = [System.Collections.Generic.List[PSCustomObject]]::new()
$healthReport  = [System.Collections.Generic.List[PSCustomObject]]::new()

$hostProps = @(
    "Name", "Runtime.ConnectionState", "Runtime.InMaintenanceMode",
    "Config.Network", "Config.VirtualNicManagerInfo", "Config.VsanHostConfig",
    "Config.Product", "Config.StorageDevice.ScsiLun", "Summary.Hardware",
    "ConfigManager.NetworkSystem"
)

$ci = 0
foreach ($cl in $vsanClusters) {
    $ci++
    Write-Progress -Activity "vSAN cluster map" -Status $cl.Name -PercentComplete (($ci / $vsanClusters.Count) * 100)
    Write-Log "===== Cluster $($cl.Name) =====" "SUCCESS"
    $clMoRef = $cl.ExtensionData.MoRef
    $dcName = try { (Get-Datacenter -Server $server -Cluster $cl -ErrorAction Stop).Name } catch { "" }

    # --- 1. Cluster configuration ---
    $cfg = $null
    if ($configSystem) {
        try { $cfg = $configSystem.VsanClusterGetConfig($clMoRef) } catch { Write-Log "$($cl.Name): VsanClusterGetConfig failed: $($_.Exception.Message)" "WARN" }
    }
    $esa      = [bool](Get-Prop $cfg @('VsanEsaEnabled'))
    $de       = Get-Prop $cfg @('DataEfficiencyConfig')
    $enc      = Get-Prop $cfg @('DataEncryptionConfig')
    $dit      = Get-Prop $cfg @('DataInTransitEncryptionConfig')
    $fs       = Get-Prop $cfg @('FileServiceConfig')
    $maxCfg   = Get-Prop $cfg @('VsanMaxConfig')
    $kmsId    = if ($enc -and $enc.KmsProviderId) { "$($enc.KmsProviderId.Id)" } else { "" }

    # --- 2. Witness ---
    $witnesses = @()
    if ($stretchSystem) {
        try { $witnesses = @($stretchSystem.VSANVcGetWitnessHosts($clMoRef)) } catch { Write-Log "$($cl.Name): VSANVcGetWitnessHosts failed: $($_.Exception.Message)" "WARN" }
    }
    $witnesses = @($witnesses | Where-Object { $_ })
    $clHosts = @(Get-VMHost -Server $server -Location $cl | Sort-Object Name)
    $vsanDs = $dsByCluster[$cl.Name].Local
    $remoteDs = @($dsByCluster[$cl.Name].Remote)
    $computeOnly = (-not $vsanDs) -and $remoteDs.Count -gt 0
    foreach ($rd in $remoteDs) { Write-Log "$($cl.Name): mounts the remote vSAN datastore $($rd.Ds.Name) of $(if ($rd.Owner) { "cluster $($rd.Owner)" } else { 'a cluster of another vCenter (or out of scope)' })" }
    $mode = if ($computeOnly) { "Compute only" }
            elseif ($maxCfg -and (Get-Prop $maxCfg @('Enabled'))) { "Storage cluster" }
            elseif ($witnesses.Count -and $clHosts.Count -le 2) { "2-node" }
            elseif ($witnesses.Count) { "Stretched" }
            else { "Standard" }
    $preferredFd = if ($witnesses.Count) { "$(Get-Prop $witnesses[0] @('PreferredFdName'))" } else { "" }
    Write-Log "$($cl.Name): vSAN $(if ($computeOnly) { 'client' } elseif ($esa) { 'ESA' } else { 'OSA' }), $mode, $($clHosts.Count) host(s)"

    # --- 6. Capacity (policies come later, the what-if needs them) ---
    $space = $null
    if ($spaceSystem -and -not $computeOnly) {
        try { $space = $spaceSystem.VsanQuerySpaceUsage($clMoRef, $null, $false) } catch { Write-Log "$($cl.Name): VsanQuerySpaceUsage failed: $($_.Exception.Message)" "WARN" }
    }
    $ratio = Get-Prop $space @('SpaceEfficiencyRatio')
    $threshold = Get-Prop $space @('CapacityHealthThreshold')

    # --- 8. vSAN health: last cached results (fetchFromCache), no test is run ---
    # The method has more parameters in each vSAN release: call it by reflection, with the
    # cluster and fetchFromCache = true, every other parameter null.
    $overallHealth = ""
    if ($healthSystem) {
        try {
            $method = $healthSystem.GetType().GetMethods() | Where-Object { $_.Name -eq 'VsanQueryVcClusterHealthSummary' } | Sort-Object { $_.GetParameters().Count } -Descending | Select-Object -First 1
            if (-not $method) { throw "VsanQueryVcClusterHealthSummary not found" }
            $callArgs = foreach ($prm in $method.GetParameters()) {
                switch -Regex ($prm.Name) {
                    '^cluster$'        { $clMoRef }
                    '^fetchFromCache$' { $true }
                    default            { $null }
                }
            }
            $summary = $method.Invoke($healthSystem, [object[]]@($callArgs))
            $overallHealth = "$(Get-Prop $summary @('OverallHealth'))"
            foreach ($grp in @(Get-Prop $summary @('Groups'))) {
                if (-not $grp) { continue }
                foreach ($test in @(Get-Prop $grp @('GroupTests'))) {
                    if (-not $test) { continue }
                    $healthReport.Add([PSCustomObject][ordered]@{
                        Cluster = $cl.Name
                        Group   = "$(Get-Prop $grp @('GroupName'))"
                        Test    = "$(Get-Prop $test @('TestName'))"
                        Health  = "$(Get-Prop $test @('TestHealth'))"
                        Description = "$(Get-Prop $test @('TestShortDescription'))"
                    })
                }
            }
            Write-Log "$($cl.Name): vSAN health $overallHealth, $(@($healthReport | Where-Object { $_.Cluster -eq $cl.Name -and $_.Health -in @('yellow', 'red') }).Count) test(s) yellow or red"
        } catch {
            Write-Log "$($cl.Name): vSAN health summary not read: $($_.Exception.Message)" "WARN"
        }
    }

    # --- 3, 4, 5. Hosts, disks, network ---
    $allHosts = @($clHosts | ForEach-Object { [PSCustomObject]@{ VMHost = $_; Role = "Data" } })
    foreach ($w in $witnesses) {
        $wRef = Get-Prop $w @('Host')
        if ($wRef) {
            try { $allHosts += [PSCustomObject]@{ VMHost = (Get-VIObjectByVIView -Server $server -MORef $wRef -ErrorAction Stop); Role = "Witness" } } catch { Write-Log "$($cl.Name): witness host not readable: $($_.Exception.Message)" "WARN" }
        }
    }

    foreach ($entry in $allHosts) {
        $vmh = $entry.VMHost
        Write-Log "$($cl.Name): host $($vmh.Name) ($($entry.Role))"
        try {
            $hv = Get-View -Server $server -Id $vmh.ExtensionData.MoRef -Property $hostProps -ErrorAction Stop
        } catch {
            Write-Log "$($vmh.Name): cannot read the host: $_" "ERROR"
            continue
        }
        $hw = $hv.Summary.Hardware
        $serial = ""
        if ($hw -and $hw.OtherIdentifyingInfo) {
            $tag = $hw.OtherIdentifyingInfo | Where-Object { $_.IdentifierType.Key -in @('ServiceTag', 'SerialNumberTag', 'EnclosureSerialNumberTag') -and "$($_.IdentifierValue)".Trim() -notin @('', 'None') } | Select-Object -First 1
            if ($tag) { $serial = "$($tag.IdentifierValue)".Trim() }
        }
        $fd = ""
        if ($hv.Config.VsanHostConfig -and $hv.Config.VsanHostConfig.FaultDomainInfo) { $fd = "$($hv.Config.VsanHostConfig.FaultDomainInfo.Name)" }
        if ($entry.Role -eq "Witness") { $w0 = $witnesses | Where-Object { "$((Get-Prop $_ @('Host')).Value)" -eq $vmh.ExtensionData.MoRef.Value } | Select-Object -First 1; if ($w0) { $fd = "$(Get-Prop $w0 @('FaultDomainName'))" } }

        $hostReport.Add([PSCustomObject][ordered]@{
            Cluster      = $cl.Name
            VMHost       = $vmh.Name
            Role         = $entry.Role
            FaultDomain  = $fd
            Vendor       = if ($hw) { "$($hw.Vendor)".Trim() } else { "" }
            Model        = if ($hw) { "$($hw.Model)".Trim() } else { "" }
            Serial       = $serial
            EsxiVersion  = if ($hv.Config.Product) { "$($hv.Config.Product.Version)" } else { "" }
            EsxiBuild    = if ($hv.Config.Product) { "$($hv.Config.Product.Build)" } else { "" }
            State        = if ($hv.Runtime.InMaintenanceMode) { "Maintenance" } else { "$($hv.Runtime.ConnectionState)" }
            CpuSockets   = if ($hw) { $hw.NumCpuPkgs } else { "" }
            MemoryGB     = if ($hw) { [math]::Round($hw.MemorySize / 1GB) } else { "" }
        })

        # Disks
        $lunByName = @{}
        foreach ($lun in @($hv.Config.StorageDevice.ScsiLun)) { if ($lun.CanonicalName) { $lunByName[$lun.CanonicalName] = $lun } }
        $addDisk = {
            param($Disk, [string]$Tier, [string]$Group)
            $diskReport.Add([PSCustomObject][ordered]@{
                Cluster   = $cl.Name
                VMHost    = $vmh.Name
                Role      = $entry.Role
                Tier      = $Tier
                DiskGroup = $Group
                Device    = "$($Disk.CanonicalName)"
                Vendor    = "$($Disk.Vendor)".Trim()
                Model     = "$($Disk.Model)".Trim()
                SizeGB    = Get-DiskGb $Disk
                Ssd       = ConvertTo-YesNo $Disk.Ssd
            })
        }
        $maps = @()
        if ($hv.Config.VsanHostConfig.StorageInfo) { $maps = @($hv.Config.VsanHostConfig.StorageInfo.DiskMapping) }
        $maps = @($maps | Where-Object { $_ })
        if ($maps.Count) {
            $g = 0
            foreach ($m in $maps) {
                $g++
                & $addDisk $m.Ssd "Cache" "DG$g"
                foreach ($d in @($m.NonSsd)) { & $addDisk $d "Capacity" "DG$g" }
            }
        } elseif ($esa -and -not $computeOnly -and -not $NoEsxcli -and $entry.Role -eq "Data") {
            try {
                $esxcli = Get-EsxCli -Server $server -VMHost $vmh -V2 -ErrorAction Stop
                $pool = @($esxcli.vsan.storagepool.list.Invoke())
                foreach ($p in $pool) {
                    $dev = "$(Get-Prop $p @('Device', 'DeviceName', 'DisplayName'))"
                    $lun = $lunByName[$dev]
                    if ($lun) { & $addDisk $lun "StoragePool" "Pool" }
                    else { $diskReport.Add([PSCustomObject][ordered]@{ Cluster = $cl.Name; VMHost = $vmh.Name; Role = $entry.Role; Tier = "StoragePool"; DiskGroup = "Pool"; Device = $dev; Vendor = ""; Model = ""; SizeGB = ""; Ssd = "Yes" }) }
                }
            } catch {
                Write-Log "$($vmh.Name): esxcli vsan storagepool list failed: $($_.Exception.Message)" "WARN"
            }
        }

        # Network: services per VMkernel adapter
        $net = $hv.Config.Network
        $servicesByVmk = @{}
        if ($hv.Config.VirtualNicManagerInfo) {
            foreach ($nc in $hv.Config.VirtualNicManagerInfo.NetConfig) {
                $deviceByKey = @{}
                foreach ($cv in $nc.CandidateVnic) { $deviceByKey[$cv.Key] = $cv.Device }
                foreach ($sel in $nc.SelectedVnic) {
                    $dev = $deviceByKey[$sel]
                    if (-not $dev) { $dev = ($sel -split '-')[-1] }
                    if (-not $servicesByVmk.ContainsKey($dev)) { $servicesByVmk[$dev] = [System.Collections.Generic.List[string]]::new() }
                    $servicesByVmk[$dev].Add($nc.NicType)
                }
            }
        }
        $pnicByDevice = @{}; $pnicByKey = @{}
        foreach ($p in @($net.Pnic | Where-Object { $_ -and $_.Device })) { $pnicByDevice[$p.Device] = $p; if ($p.Key) { $pnicByKey[$p.Key] = $p } }
        # uplink name -> vmnic, per VDS
        $nicOfUplink = @{}
        foreach ($ps in $net.ProxySwitch) {
            $upName = @{}
            foreach ($kv in $ps.UplinkPort) { $upName[$kv.Key] = $kv.Value }
            if ($ps.Spec -and $ps.Spec.Backing -and $ps.Spec.Backing.PnicSpec) {
                foreach ($spec in $ps.Spec.Backing.PnicSpec) {
                    if ($spec.UplinkPortKey -and $upName.ContainsKey($spec.UplinkPortKey)) { $nicOfUplink["$($ps.DvsUuid)|$($upName[$spec.UplinkPortKey])"] = $spec.PnicDevice }
                }
            }
        }
        $vssPgByName = @{}
        foreach ($spg in $net.Portgroup) { $vssPgByName[$spg.Spec.Name] = $spg }
        $hintByNic = @{}
        try {
            $netSys = Get-View -Server $server -Id $hv.ConfigManager.NetworkSystem -ErrorAction Stop
            foreach ($hint in @($netSys.QueryNetworkHint($null) | Where-Object { $_ -and $_.Device })) { $hintByNic[$hint.Device] = $hint }
        } catch {
            Write-Log "$($vmh.Name): QueryNetworkHint failed: $($_.Exception.Message)" "WARN"
        }
        $neighborOf = {
            param([string]$Nic)
            $hint = if ($Nic) { $hintByNic[$Nic] } else { $null }
            if (-not $hint) { return "" }
            if ($hint.ConnectedSwitchPort -and $hint.ConnectedSwitchPort.DevId) { return "$($hint.ConnectedSwitchPort.DevId) $($hint.ConnectedSwitchPort.PortId)".Trim() }
            if ($hint.LldpInfo -and $hint.LldpInfo.Parameter) {
                $sn = $hint.LldpInfo.Parameter | Where-Object { $_.Key -in @('System Name', 'SystemName') } | Select-Object -First 1
                $sw = if ($sn) { "$($sn.Value)".Trim() } else { "$($hint.LldpInfo.ChassisId)" }
                return "$sw $($hint.LldpInfo.PortId)".Trim()
            }
            return ""
        }

        foreach ($vnic in ($net.Vnic | Sort-Object { [int]($_.Device -replace '\D', '0') }, Device)) {
            $spec = $vnic.Spec
            $switchName = ""; $pgName = ""; $active = @(); $standby = @()
            if ($spec.DistributedVirtualPort) {
                $dvp = $spec.DistributedVirtualPort
                $ps = $net.ProxySwitch | Where-Object { $_.DvsUuid -eq $dvp.SwitchUuid } | Select-Object -First 1
                $switchName = if ($ps) { $ps.DvsName } else { "" }
                $pg = if ($dvp.PortgroupKey) { $dvpgByKey[$dvp.PortgroupKey] } else { $null }
                $pgName = if ($pg) { $pg.Name } elseif ($dvp.PortgroupKey) { $dvp.PortgroupKey } else { "(no port group)" }
                $tp = if ($pg -and $pg.Config.DefaultPortConfig) { $pg.Config.DefaultPortConfig.UplinkTeamingPolicy } else { $null }
                if ($tp -and $tp.UplinkPortOrder) {
                    $active  = @($tp.UplinkPortOrder.ActiveUplinkPort  | ForEach-Object { $nicOfUplink["$($dvp.SwitchUuid)|$_"] } | Where-Object { $_ })
                    $standby = @($tp.UplinkPortOrder.StandbyUplinkPort | ForEach-Object { $nicOfUplink["$($dvp.SwitchUuid)|$_"] } | Where-Object { $_ })
                }
            } elseif ($vnic.Portgroup) {
                $pgName = $vnic.Portgroup
                $spg = $vssPgByName[$vnic.Portgroup]
                if ($spg) {
                    $switchName = $spg.Vswitch -replace '^.*-', ''
                    $order = if ($spg.ComputedPolicy -and $spg.ComputedPolicy.NicTeaming) { $spg.ComputedPolicy.NicTeaming.NicOrder } else { $null }
                    if ($order) { $active = @($order.ActiveNic | Where-Object { $_ }); $standby = @($order.StandbyNic | Where-Object { $_ }) }
                }
            }
            $active = @($active | Where-Object { $_ }); $standby = @($standby | Where-Object { $_ })
            $speeds = @($active | ForEach-Object { $p = $pnicByDevice["$_"]; if ($p -and $p.LinkSpeed) { $p.LinkSpeed.SpeedMb } else { 0 } })
            $svc = if ($servicesByVmk.ContainsKey($vnic.Device)) { @($servicesByVmk[$vnic.Device]) } else { @() }
            $netReport.Add([PSCustomObject][ordered]@{
                Cluster         = $cl.Name
                VMHost          = $vmh.Name
                Role            = $entry.Role
                Vmk             = $vnic.Device
                Services        = ($svc -join ",")
                IP              = "$($spec.Ip.IpAddress)"
                Mtu             = $spec.Mtu
                NetStack        = if ($spec.NetStackInstanceKey) { $spec.NetStackInstanceKey } else { "defaultTcpipStack" }
                Switch          = $switchName
                PortGroup       = $pgName
                ActiveNics      = ($active -join ",")
                StandbyNics     = ($standby -join ",")
                ActiveSpeedMb   = ($speeds -join ",")
                ActiveNeighbors = (@($active | ForEach-Object { "$_=$(& $neighborOf $_)" }) -join "|")
                StandbyNeighbors = (@($standby | ForEach-Object { "$_=$(& $neighborOf $_)" }) -join "|")
            })
        }
    }

    # --- 7. Storage policies in use ---
    $policyNames = @()
    if (-not $NoPolicyScan -and $vsanDs) {
        try {
            $vms = @(Get-VM -Server $server -Location $cl -ErrorAction Stop | Where-Object { $_.ExtensionData.Datastore.Value -contains $vsanDs.ExtensionData.MoRef.Value })
            if ($vms.Count) {
                $conf = @(Get-SpbmEntityConfiguration -Server $server -VM $vms -ErrorAction Stop)
                foreach ($grp in ($conf | Where-Object { $_.StoragePolicy } | Group-Object { $_.StoragePolicy.Name } | Sort-Object Count -Descending)) {
                    $pol = $grp.Group[0].StoragePolicy
                    $rules = @{}
                    foreach ($rs in @($pol.AnyOfRuleSets)) { foreach ($r in @($rs.AllOfRules)) { if ($r.Capability) { $rules[$r.Capability.Name] = "$($r.Value)" } } }
                    $prot = Get-PolicyProtection $rules
                    $policyNames += $pol
                    $policyReport.Add([PSCustomObject][ordered]@{
                        Cluster       = $cl.Name
                        Policy        = $grp.Name
                        PolicyId      = "$($pol.Id)"
                        VmCount       = $grp.Count
                        Protection    = $prot.Text
                        Rules         = (($rules.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "; ")
                        WhatIfTotalGB = ""
                        WhatIfFreeGB  = ""
                    })
                }
            }
            Write-Log "$($cl.Name): $($vms.Count) VM(s) on the vSAN datastore, $(@($policyReport | Where-Object { $_.Cluster -eq $cl.Name }).Count) storage polic(ies) in use"
        } catch {
            Write-Log "$($cl.Name): storage policy scan failed: $($_.Exception.Message)" "WARN"
        }
    }

    # What-if capacity per policy in use (computed by vCenter)
    $clPolicies = @($policyReport | Where-Object { $_.Cluster -eq $cl.Name })
    if ($spaceSystem -and $clPolicies.Count) {
        try {
            $specs = @($clPolicies | ForEach-Object {
                $profSpec = New-Object VMware.Vim.VirtualMachineDefinedProfileSpec
                $profSpec.ProfileId = ($_.PolicyId -replace '^.*/', '')
                $profSpec
            })
            $wi = $spaceSystem.VsanQuerySpaceUsage($clMoRef, $specs, $true)
            foreach ($w in @($wi.WhatifCapacities)) {
                $wPolicy = "$((Get-Prop $w @('StoragePolicy')))"
                $row = $clPolicies | Where-Object { $wPolicy -and ($_.PolicyId -like "*$wPolicy*" -or $wPolicy -like "*$($_.PolicyId -replace '^.*/', '')*") } | Select-Object -First 1
                if ($row) {
                    $row.WhatIfTotalGB = [math]::Round([double](Get-Prop $w @('TotalWhatifCapacityB')) / 1e9)
                    $row.WhatIfFreeGB  = [math]::Round([double](Get-Prop $w @('FreeWhatifCapacityB')) / 1e9)
                }
            }
        } catch {
            Write-Log "$($cl.Name): what-if capacity failed: $($_.Exception.Message)" "WARN"
        }
    }

    $witnessHost = $hostReport | Where-Object { $_.Cluster -eq $cl.Name -and $_.Role -eq "Witness" } | Select-Object -First 1
    $clusterReport.Add([PSCustomObject][ordered]@{
        Cluster               = $cl.Name
        Datacenter            = $dcName
        VCenter               = $server.Name
        VCenterVersion        = "$($server.Version) build $($server.Build)"
        Architecture          = if ($computeOnly) { "" } elseif ($esa) { "ESA" } else { "OSA" }
        Mode                  = $mode
        Hosts                 = $clHosts.Count
        Datastore             = if ($vsanDs) { $vsanDs.Name } else { "" }
        TotalGB               = if ($space) { [math]::Round([double](Get-Prop $space @('TotalCapacityB')) / 1e9) } else { "" }
        FreeGB                = if ($space) { [math]::Round([double](Get-Prop $space @('FreeCapacityB')) / 1e9) } else { "" }
        EfficiencyRatio       = if ($ratio) { "$(Get-Prop $ratio @('OverallRatio'))" } else { "" }
        WarningThresholdGB    = if ($threshold -and (Get-Prop $threshold @('YellowValue'))) { [math]::Round([double](Get-Prop $threshold @('YellowValue')) / 1e9) } else { "" }
        ErrorThresholdGB      = if ($threshold -and (Get-Prop $threshold @('RedValue'))) { [math]::Round([double](Get-Prop $threshold @('RedValue')) / 1e9) } else { "" }
        CustomThreshold       = if ($threshold) { ConvertTo-YesNo (Get-Prop $threshold @('Enabled')) } else { "" }
        OverallHealth         = $overallHealth
        Deduplication         = if ($de) { ConvertTo-YesNo $de.DedupEnabled } else { "" }
        Compression           = if ($de) { ConvertTo-YesNo $de.CompressionEnabled } else { "" }
        Encryption            = if ($enc) { ConvertTo-YesNo $enc.EncryptionEnabled } else { "" }
        Kms                   = $kmsId
        DataInTransitEncryption = if ($dit) { ConvertTo-YesNo $dit.Enabled } else { "" }
        FileService           = if ($fs) { ConvertTo-YesNo $fs.Enabled } else { "" }
        StorageCluster        = if ($maxCfg) { ConvertTo-YesNo (Get-Prop $maxCfg @('Enabled')) } else { "" }
        PreferredFaultDomain  = $preferredFd
        WitnessHost           = if ($witnessHost) { $witnessHost.VMHost } else { "" }
        RemoteDatastores      = (@($remoteDs | ForEach-Object { "$($_.Ds.Name)@$($_.Owner)" }) -join '|')
        RemoteClients         = ""
    })
}
Write-Progress -Activity "vSAN cluster map" -Completed

# Server side of the remote datastores: clusters of this vCenter that mount it
foreach ($row in $clusterReport) {
    if (-not $row.Datastore) { continue }
    $clients = @($dsByCluster.Keys | Where-Object { $k = $_; @($dsByCluster[$k].Remote | Where-Object { $_.Ds.Name -eq $row.Datastore }).Count } | Sort-Object)
    $row.RemoteClients = $clients -join '|'
    if ($clients.Count) { Write-Log "$($row.Cluster): vSAN datastore $($row.Datastore) also mounted by $($clients -join ', ')" }
}

#endregion

#region --- Export ---

if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
$exports = @(
    @{ Rows = $clusterReport; Name = "VsanClusters" },
    @{ Rows = $hostReport;    Name = "VsanHosts" },
    @{ Rows = $diskReport;    Name = "VsanDisks" },
    @{ Rows = $netReport;     Name = "VsanNetwork" },
    @{ Rows = $policyReport;  Name = "VsanPolicies" },
    @{ Rows = $healthReport;  Name = "VsanHealth" }
)
foreach ($export in $exports) {
    $path = Join-Path $OutputFolder "$FilePrefix-$($export.Name).csv"
    if ($export.Rows.Count) {
        $export.Rows | Export-Csv -Path $path -NoTypeInformation -Encoding UTF8 -Delimiter ";"
        Write-Log "$($export.Name): $($export.Rows.Count) row(s) -> $path" "SUCCESS"
    } else {
        Write-Log "$($export.Name): no row, file not written." "WARN"
    }
}

#endregion

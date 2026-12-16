<#
.SYNOPSIS
    Maps the host networking of ESXi hosts managed by a vCenter: vSphere Distributed Switches,
    uplinks, vmnics, port groups / VLANs, VMkernel adapters, and the physical switch ports seen
    in front of each vmnic through CDP or LLDP. Exports CSV reports.

.DESCRIPTION
    Supported targets:
      - VCF 5.2.x : vCenter 8.0 U3 / ESXi 8.0 U3
      - VCF 9.x   : vCenter 9.x / ESXi 9.x

    Scope: the whole vCenter (default), one or more clusters (-ClusterName) or one or more
    hosts (-VMHostName). Wildcards are accepted.

    For every host in scope (Connected or in Maintenance mode), the script:
      1. Reads the host network configuration (one Get-View call per host)
      2. Maps each physical NIC (vmnic) to its switch: VDS name + uplink name (uplink1...),
         or Standard vSwitch, or "unused"
      3. Asks the host for its CDP / LLDP neighbors (HostNetworkSystem.QueryNetworkHint):
         switch name, switch port, platform, management address, native VLAN...
      4. Reads the vSAN fault domain of the host (sites of a stretched cluster)
      5. Lists the VMkernel adapters: switch, port group, VLAN, IP / mask / gateway, MTU,
         TCP/IP stack and enabled services (Management, vMotion, vSAN, NSX TEP...)
    Then it lists the distributed port groups of the VDS in scope (VLAN / trunk / PVLAN /
    NSX segment, teaming policy, active and standby uplinks).

    Three CSV files are written (";" delimiter, UTF-8):
      <prefix>-Uplinks.csv    one row per host vmnic, with the CDP and LLDP neighbor
      <prefix>-VMkernel.csv   one row per host VMkernel adapter
      <prefix>-PortGroups.csv one row per distributed port group of the VDS in scope

    The script is read-only: it changes nothing on vCenter, the hosts or the switches.

.PARAMETER vCenterServer
    FQDN or IP of the vCenter server. Not needed if already connected
    (the current default connection is then used).

.PARAMETER ClusterName
    Limit the scope to these clusters (wildcards accepted).

.PARAMETER VMHostName
    Limit the scope to these hosts, as named in vCenter (wildcards accepted).

.PARAMETER OutputFolder
    Folder for the CSV files. Default: current folder. Created if missing.

.PARAMETER FilePrefix
    File name prefix. Default: VdsNetworkMap-<yyyyMMdd-HHmmss>.

.EXAMPLE
    .\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local

    Whole vCenter.

.EXAMPLE
    .\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01"

    One cluster.

.EXAMPLE
    .\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01" -OutputFolder C:\Reports -FilePrefix wld01
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports\wld01

    Collect, then draw the network LLD of the cluster (HTML + draw.io).

.EXAMPLE
    .\Get-VdsNetworkMap.ps1 -VMHostName "esx01.example.local" -OutputFolder C:\Reports

    One host, reusing an existing Connect-VIServer session.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.2.0
    Changelog:
      1.2.0 (2026-12-16) - New HostVendor, HostModel and EsxiVersion columns in the Uplinks report
                           (server vendor and model, ESXi version and build), used by
                           New-VdsLldDiagram.ps1 and New-VcfNetworkOverview.ps1 to show the vendor.
      1.1.0 (2026-12-16) - New VsanFaultDomain column in the Uplinks report (vSAN fault domain
                           of the host, e.g. the sites of a stretched cluster), used by
                           New-VdsLldDiagram.ps1 to place hosts per site.
      1.0.2 (2026-12-15) - Fix: "Index operation failed" for VMkernel adapters on a distributed
                           port without port group (NSX TEP vmk10 / vmk11).
      1.0.1 (2026-12-15) - Fix: VDS read failed (invalid property path), which left the VDS
                           version / discovery columns and the PortGroups report empty.
                           Fix: Cluster column showed System.String[].
                           Empty reports are no longer written as BOM-only files.
      1.0.0 (2026-12-15) - First version: vmnic / VDS uplink mapping, CDP and LLDP neighbors,
                           VMkernel adapters, distributed port groups, CSV export.

    Requires PowerCLI (VCF.PowerCLI or VMware.PowerCLI), Windows PowerShell 5.1 or PowerShell 7+.
    Read-only vCenter account is enough.
    CDP / LLDP data is only received if the VDS discovery protocol is in "Listen" or "Both"
    mode, and the physical switch sends it. A VDS uses either CDP or LLDP, never both.
    A Standard vSwitch only supports CDP.
#>

[CmdletBinding(DefaultParameterSetName = 'All')]
param(
    [Parameter(Mandatory = $false)]
    [string]$vCenterServer,

    [Parameter(Mandatory = $true, ParameterSetName = 'Cluster')]
    [string[]]$ClusterName,

    [Parameter(Mandatory = $true, ParameterSetName = 'Host')]
    [string[]]$VMHostName,

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder = ".",

    [Parameter(Mandatory = $false)]
    [string]$FilePrefix = "VdsNetworkMap-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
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

# Text of a distributed port group VLAN setting: "VLAN 100", "Trunk 0-4094", "PVLAN 200", "None"
function Get-VlanText {
    param($VlanSpec)
    if ($null -eq $VlanSpec) { return "" }
    $typeName = $VlanSpec.GetType().Name
    switch -Wildcard ($typeName) {
        "*VlanIdSpec" {
            if ($VlanSpec.VlanId -eq 0) { return "None" }
            return "VLAN $($VlanSpec.VlanId)"
        }
        "*TrunkVlanSpec" {
            $ranges = foreach ($r in $VlanSpec.VlanId) {
                if ($r.Start -eq $r.End) { "$($r.Start)" } else { "$($r.Start)-$($r.End)" }
            }
            return "Trunk " + ($ranges -join ",")
        }
        "*PvlanSpec" { return "PVLAN $($VlanSpec.PvlanId)" }
        default { return $typeName }
    }
}

# Value of an LLDP TLV, trying several key spellings (they differ between ESXi builds)
function Get-LldpValue {
    param($LldpInfo, [string[]]$Keys)
    if (-not $LldpInfo -or -not $LldpInfo.Parameter) { return "" }
    foreach ($k in $Keys) {
        $p = $LldpInfo.Parameter | Where-Object { $_.Key -eq $k } | Select-Object -First 1
        if ($p -and "$($p.Value)" -ne "") { return "$($p.Value)".Trim() }
    }
    return ""
}

function Get-FirstValue {
    param([object[]]$Values)
    foreach ($v in $Values) { if ("$v" -ne "") { return "$v" } }
    return ""
}

#endregion

#region --- vCenter Connection ---

if (-not $global:DefaultVIServer -or $global:DefaultVIServer.IsConnected -eq $false) {
    if (-not $vCenterServer) {
        $vCenterServer = Read-Host "Enter vCenter Server FQDN/IP"
    }
    Write-Log "Connecting to vCenter: $vCenterServer"
    try {
        $server = Connect-VIServer -Server $vCenterServer -ErrorAction Stop
        Write-Log "Connected to $vCenterServer" "SUCCESS"
    } catch {
        Write-Log "Failed to connect to vCenter: $_" "ERROR"
        exit 1
    }
} elseif ($vCenterServer -and $global:DefaultVIServer.Name -ne $vCenterServer) {
    # Connected, but to another vCenter: reuse a session to the requested one or open it
    $server = $global:DefaultVIServers | Where-Object { $_.Name -eq $vCenterServer -and $_.IsConnected } | Select-Object -First 1
    if (-not $server) {
        Write-Log "Connecting to vCenter: $vCenterServer"
        try {
            $server = Connect-VIServer -Server $vCenterServer -ErrorAction Stop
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

#endregion

#region --- Scope ---

try {
    switch ($PSCmdlet.ParameterSetName) {
        'Cluster' {
            $clusters = Get-Cluster -Server $server -Name $ClusterName -ErrorAction Stop
            $vmHosts  = $clusters | Get-VMHost -Server $server
        }
        'Host' {
            $vmHosts = Get-VMHost -Server $server -Name $VMHostName -ErrorAction Stop
        }
        default {
            $vmHosts = Get-VMHost -Server $server
        }
    }
} catch {
    Write-Log "Scope error: $_" "ERROR"
    exit 1
}

$vmHosts = @($vmHosts | Sort-Object Name -Unique)
if ($vmHosts.Count -eq 0) {
    Write-Log "No ESXi host found in the requested scope." "WARN"
    exit 0
}
Write-Log "$($vmHosts.Count) host(s) in scope on $($server.Name)"

# Cluster name per host (MoRef value -> cluster name)
$clusterByHost = @{}
foreach ($cv in (Get-View -Server $server -ViewType ClusterComputeResource -Property Name, Host)) {
    foreach ($h in $cv.Host) { $clusterByHost[$h.Value] = $cv.Name }
}

# VDS (by UUID) and distributed port groups (by key), read once.
# "Config" is read whole: LinkDiscoveryProtocolConfig only exists on the VMware VDS subtype
# (VMwareDVSConfigInfo), and a property path into a subtype is rejected by vCenter.
$vdsByUuid  = @{}
$vdsByMoRef = @{}
$dvpgByKey  = @{}
try {
    foreach ($dv in (Get-View -Server $server -ViewType VmwareDistributedVirtualSwitch -Property Name, Uuid, Config, Summary.ProductInfo -ErrorAction Stop)) {
        $vdsByUuid[$dv.Uuid] = $dv
        $vdsByMoRef[$dv.MoRef.Value] = $dv
    }
    foreach ($pg in (Get-View -Server $server -ViewType DistributedVirtualPortgroup -Property Name, Key, Config -ErrorAction Stop)) {
        $dvpgByKey[$pg.Key] = $pg
    }
} catch {
    Write-Log "Cannot read the distributed switches / port groups: $_" "ERROR"
    exit 1
}
Write-Log "$($vdsByUuid.Count) VDS and $($dvpgByKey.Count) distributed port group(s) found"

function Get-DvpgInfo {
    param($Pg)
    $info = [ordered]@{ Vlan = ""; Teaming = ""; ActiveUplinks = ""; StandbyUplinks = "" }
    if (-not $Pg) { return $info }
    $portCfg = $Pg.Config.DefaultPortConfig
    if ($Pg.Config.BackingType -eq "nsx") {
        $info.Vlan = "NSX segment"
    } elseif ($portCfg) {
        $info.Vlan = Get-VlanText $portCfg.Vlan
    }
    if ($portCfg -and $portCfg.UplinkTeamingPolicy) {
        $tp = $portCfg.UplinkTeamingPolicy
        if ($tp.Policy) { $info.Teaming = "$($tp.Policy.Value)" }
        if ($tp.UplinkPortOrder) {
            $info.ActiveUplinks  = ($tp.UplinkPortOrder.ActiveUplinkPort  -join ",")
            $info.StandbyUplinks = ($tp.UplinkPortOrder.StandbyUplinkPort -join ",")
        }
    }
    return $info
}

#endregion

#region --- Per-host collection ---

$uplinkReport = [System.Collections.Generic.List[PSCustomObject]]::new()
$vmkReport    = [System.Collections.Generic.List[PSCustomObject]]::new()
$vdsInScope   = @{}
$skipped      = [System.Collections.Generic.List[string]]::new()

$hostProps = @(
    "Name",
    "Config.Network",
    "Config.VirtualNicManagerInfo",
    "Config.VsanHostConfig",
    "Config.Product",
    "Summary.Hardware",
    "ConfigManager.NetworkSystem"
)

$i = 0
foreach ($vmh in $vmHosts) {
    $i++
    Write-Progress -Activity "VDS network map" -Status $vmh.Name -PercentComplete (($i / $vmHosts.Count) * 100)

    if ($vmh.ConnectionState -notin @("Connected", "Maintenance")) {
        Write-Log "$($vmh.Name): state $($vmh.ConnectionState), skipped." "WARN"
        $skipped.Add($vmh.Name)
        continue
    }

    Write-Log "Processing host: $($vmh.Name)"
    $hostCluster = if ($clusterByHost.ContainsKey($vmh.ExtensionData.MoRef.Value)) { $clusterByHost[$vmh.ExtensionData.MoRef.Value] } else { "(standalone)" }

    try {
        $hv  = Get-View -Server $server -Id $vmh.ExtensionData.MoRef -Property $hostProps -ErrorAction Stop
        $net = $hv.Config.Network
    } catch {
        Write-Log "$($vmh.Name): cannot read network config: $_" "ERROR"
        $skipped.Add($vmh.Name)
        continue
    }

    # vSAN fault domain of the host (e.g. preferred / secondary site of a stretched cluster)
    $faultDomain = ""
    if ($hv.Config.VsanHostConfig -and $hv.Config.VsanHostConfig.FaultDomainInfo) {
        $faultDomain = "$($hv.Config.VsanHostConfig.FaultDomainInfo.Name)"
    }

    # Server hardware and ESXi version (vendor shown on the diagrams)
    $hwVendor = if ($hv.Summary.Hardware) { "$($hv.Summary.Hardware.Vendor)".Trim() } else { "" }
    $hwModel  = if ($hv.Summary.Hardware) { "$($hv.Summary.Hardware.Model)".Trim() } else { "" }
    $esxiVer  = if ($hv.Config.Product) { "$($hv.Config.Product.Version) build $($hv.Config.Product.Build)" } else { "" }

    # --- vmnic -> switch / uplink mapping ---
    $pnicByKey = @{}
    foreach ($p in $net.Pnic) { $pnicByKey[$p.Key] = $p }

    $switchOfNic = @{}   # vmnic -> @{ Type; Name; Uplink; Discovery; Mtu; Version }
    foreach ($ps in $net.ProxySwitch) {
        $vds = $vdsByUuid[$ps.DvsUuid]
        if ($vds) { $vdsInScope[$ps.DvsUuid] = $vds }
        $discovery = ""
        if ($vds -and $vds.Config.LinkDiscoveryProtocolConfig) {
            $ldp = $vds.Config.LinkDiscoveryProtocolConfig
            $discovery = "$($ldp.Protocol)/$($ldp.Operation)"
        }
        $uplinkName = @{}
        foreach ($kv in $ps.UplinkPort) { $uplinkName[$kv.Key] = $kv.Value }
        $pnicSpecs = @()
        if ($ps.Spec -and $ps.Spec.Backing -and $ps.Spec.Backing.PnicSpec) { $pnicSpecs = $ps.Spec.Backing.PnicSpec }
        foreach ($spec in $pnicSpecs) {
            $switchOfNic[$spec.PnicDevice] = @{
                Type      = "VDS"
                Name      = $ps.DvsName
                Uplink    = if ($spec.UplinkPortKey -and $uplinkName.ContainsKey($spec.UplinkPortKey)) { $uplinkName[$spec.UplinkPortKey] } else { "" }
                Discovery = $discovery
                Mtu       = $ps.Mtu
                Version   = if ($vds) { $vds.Summary.ProductInfo.Version } else { "" }
            }
        }
    }
    foreach ($vss in $net.Vswitch) {
        $cdp = if ($vss.Spec.Bridge -and $vss.Spec.Bridge.LinkDiscoveryProtocolConfig) {
            "$($vss.Spec.Bridge.LinkDiscoveryProtocolConfig.Protocol)/$($vss.Spec.Bridge.LinkDiscoveryProtocolConfig.Operation)"
        } else { "" }
        foreach ($pk in $vss.Pnic) {
            $p = $pnicByKey[$pk]
            if (-not $p) { continue }
            $switchOfNic[$p.Device] = @{
                Type = "vSS"; Name = $vss.Name; Uplink = ""; Discovery = $cdp; Mtu = $vss.Mtu; Version = ""
            }
        }
    }

    # --- CDP / LLDP neighbors ---
    $hintByNic = @{}
    try {
        $netSys = Get-View -Server $server -Id $hv.ConfigManager.NetworkSystem -ErrorAction Stop
        foreach ($h in $netSys.QueryNetworkHint($null)) { $hintByNic[$h.Device] = $h }
    } catch {
        Write-Log "$($vmh.Name): QueryNetworkHint failed: $_" "WARN"
    }

    foreach ($p in ($net.Pnic | Sort-Object { [int]($_.Device -replace '\D', '0') }, Device)) {
        $sw   = $switchOfNic[$p.Device]
        $hint = $hintByNic[$p.Device]
        $cdp  = if ($hint) { $hint.ConnectedSwitchPort } else { $null }
        $lldp = if ($hint) { $hint.LldpInfo } else { $null }

        $lldpSysName  = Get-LldpValue $lldp @("System Name", "SystemName")
        $lldpPortDesc = Get-LldpValue $lldp @("Port Description", "PortDescription")
        $lldpMgmt     = Get-LldpValue $lldp @("Management Address", "ManagementAddress")
        $lldpSysDesc  = Get-LldpValue $lldp @("System Description", "SystemDescription")
        $lldpVlan     = Get-LldpValue $lldp @("Port VLAN ID", "Port VLAN Identifier", "VLAN ID", "Vlan")
        $lldpRaw = ""
        if ($lldp -and $lldp.Parameter) {
            $lldpRaw = ($lldp.Parameter | ForEach-Object { "$($_.Key)=$("$($_.Value)".Trim())" }) -join " | "
        }

        $cdpDevId = if ($cdp) { "$($cdp.DevId)" } else { "" }
        $cdpPort  = if ($cdp) { "$($cdp.PortId)" } else { "" }
        $cdpMgmt  = if ($cdp) { Get-FirstValue @($cdp.MgmtAddr, $cdp.Address) } else { "" }

        $source = if ($cdpDevId) { "CDP" } elseif ($lldp) { "LLDP" } else { "" }

        $uplinkReport.Add([PSCustomObject][ordered]@{
            Cluster               = $hostCluster
            VMHost                = $vmh.Name
            VsanFaultDomain       = $faultDomain
            HostVendor            = $hwVendor
            HostModel             = $hwModel
            EsxiVersion           = $esxiVer
            Vmnic                 = $p.Device
            Mac                   = $p.Mac
            LinkUp                = [bool]$p.LinkSpeed
            SpeedMb               = if ($p.LinkSpeed) { $p.LinkSpeed.SpeedMb } else { "" }
            FullDuplex            = if ($p.LinkSpeed) { $p.LinkSpeed.Duplex } else { "" }
            Driver                = $p.Driver
            PciSlot               = $p.Pci
            SwitchType            = if ($sw) { $sw.Type } else { "Unused" }
            Switch                = if ($sw) { $sw.Name } else { "" }
            SwitchVersion         = if ($sw) { $sw.Version } else { "" }
            SwitchMtu             = if ($sw) { $sw.Mtu } else { "" }
            Uplink                = if ($sw) { $sw.Uplink } else { "" }
            DiscoveryConfig       = if ($sw) { $sw.Discovery } else { "" }
            NeighborSource        = $source
            NeighborSwitch        = Get-FirstValue @($cdpDevId, $lldpSysName, $(if ($lldp) { $lldp.ChassisId }))
            NeighborPort          = Get-FirstValue @($cdpPort, $(if ($lldp) { $lldp.PortId }), $lldpPortDesc)
            NeighborMgmtAddress   = Get-FirstValue @($cdpMgmt, $lldpMgmt)
            CdpDeviceId           = $cdpDevId
            CdpPortId             = $cdpPort
            CdpPlatform           = if ($cdp) { $cdp.HardwarePlatform } else { "" }
            CdpSoftwareVersion    = if ($cdp) { "$($cdp.SoftwareVersion)".Trim() } else { "" }
            CdpMgmtAddress        = $cdpMgmt
            CdpNativeVlan         = if ($cdp) { $cdp.Vlan } else { "" }
            CdpMtu                = if ($cdp) { $cdp.Mtu } else { "" }
            CdpSystemName         = if ($cdp) { $cdp.SystemName } else { "" }
            CdpLocation           = if ($cdp) { $cdp.Location } else { "" }
            LldpChassisId         = if ($lldp) { $lldp.ChassisId } else { "" }
            LldpPortId            = if ($lldp) { $lldp.PortId } else { "" }
            LldpSystemName        = $lldpSysName
            LldpPortDescription   = $lldpPortDesc
            LldpMgmtAddress       = $lldpMgmt
            LldpPortVlan          = $lldpVlan
            LldpSystemDescription = $lldpSysDesc
            LldpRawParameters     = $lldpRaw
        })
    }

    # --- VMkernel adapters ---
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
    $gwByStack = @{}
    foreach ($ns in $net.NetStackInstance) {
        if ($ns.IpRouteConfig) { $gwByStack[$ns.Key] = $ns.IpRouteConfig.DefaultGateway }
    }
    $vssPgByName = @{}
    foreach ($spg in $net.Portgroup) { $vssPgByName[$spg.Spec.Name] = $spg.Spec }

    foreach ($vnic in ($net.Vnic | Sort-Object { [int]($_.Device -replace '\D', '0') }, Device)) {
        $spec  = $vnic.Spec
        $stack = if ($spec.NetStackInstanceKey) { $spec.NetStackInstanceKey } else { "defaultTcpipStack" }
        $gw = ""
        if ($spec.IpRouteSpec -and $spec.IpRouteSpec.IpRouteConfig -and $spec.IpRouteSpec.IpRouteConfig.DefaultGateway) {
            $gw = $spec.IpRouteSpec.IpRouteConfig.DefaultGateway
        } elseif ($gwByStack.ContainsKey($stack)) {
            $gw = $gwByStack[$stack]
        }

        $swType = ""; $swName = ""; $pgName = ""; $vlan = ""; $teaming = ""; $active = ""; $standby = ""
        if ($spec.DistributedVirtualPort) {
            $dvp = $spec.DistributedVirtualPort
            $swType = "VDS"
            # PortgroupKey is empty when the adapter is on a port with no distributed port group,
            # e.g. NSX TEP adapters (vmk10, vmk11) on a VDS prepared for NSX
            $vds = if ($dvp.SwitchUuid) { $vdsByUuid[$dvp.SwitchUuid] } else { $null }
            $swName = if ($vds) { $vds.Name } else { "$($dvp.SwitchUuid)" }
            $pg = if ($dvp.PortgroupKey) { $dvpgByKey[$dvp.PortgroupKey] } else { $null }
            $pgName = if ($pg) { $pg.Name } elseif ($dvp.PortgroupKey) { $dvp.PortgroupKey } elseif ($dvp.PortKey) { "(port $($dvp.PortKey), no port group)" } else { "(no port group)" }
            $pgInfo = Get-DvpgInfo $pg
            $vlan = $pgInfo.Vlan; $teaming = $pgInfo.Teaming; $active = $pgInfo.ActiveUplinks; $standby = $pgInfo.StandbyUplinks
        } elseif ($spec.OpaqueNetwork) {
            $swType = "NSX (opaque)"
            $pgName = $spec.OpaqueNetwork.OpaqueNetworkId
        } elseif ($vnic.Portgroup) {
            $swType = "vSS"
            $pgName = $vnic.Portgroup
            $spg = $vssPgByName[$vnic.Portgroup]
            if ($spg) {
                $swName = $spg.VswitchName
                $vlan = if ($spg.VlanId -eq 0) { "None" } elseif ($spg.VlanId -eq 4095) { "Trunk 0-4094" } else { "VLAN $($spg.VlanId)" }
            }
        }

        $vmkReport.Add([PSCustomObject][ordered]@{
            Cluster        = $hostCluster
            VMHost         = $vmh.Name
            Vmk            = $vnic.Device
            Services       = if ($servicesByVmk.ContainsKey($vnic.Device)) { ($servicesByVmk[$vnic.Device] | Sort-Object -Unique) -join "," } else { "" }
            TcpIpStack     = $stack
            SwitchType     = $swType
            Switch         = $swName
            PortGroup      = $pgName
            Vlan           = $vlan
            Teaming        = $teaming
            ActiveUplinks  = $active
            StandbyUplinks = $standby
            IPv4           = if ($spec.Ip) { $spec.Ip.IpAddress } else { "" }
            SubnetMask     = if ($spec.Ip) { $spec.Ip.SubnetMask } else { "" }
            Dhcp           = if ($spec.Ip) { $spec.Ip.Dhcp } else { "" }
            Gateway        = $gw
            Mtu            = $spec.Mtu
            Mac            = $spec.Mac
        })
    }
}
Write-Progress -Activity "VDS network map" -Completed

#endregion

#region --- Distributed port groups of the VDS in scope ---

$pgReport = [System.Collections.Generic.List[PSCustomObject]]::new()
foreach ($pg in ($dvpgByKey.Values | Sort-Object Name)) {
    $dvMoRef = $pg.Config.DistributedVirtualSwitch
    if (-not $dvMoRef) { continue }
    $vds = $vdsByMoRef[$dvMoRef.Value]
    if (-not $vds -or -not $vdsInScope.ContainsKey($vds.Uuid)) { continue }
    $pgInfo = Get-DvpgInfo $pg
    $pgReport.Add([PSCustomObject][ordered]@{
        Switch         = $vds.Name
        PortGroup      = $pg.Name
        UplinkPortGroup = [bool]$pg.Config.Uplink
        Backing        = if ($pg.Config.BackingType) { $pg.Config.BackingType } else { "standard" }
        Vlan           = $pgInfo.Vlan
        Teaming        = $pgInfo.Teaming
        ActiveUplinks  = $pgInfo.ActiveUplinks
        StandbyUplinks = $pgInfo.StandbyUplinks
        NsxSegmentId   = $pg.Config.LogicalSwitchUuid
        Key            = $pg.Key
    })
}

#endregion

#region --- Export & Summary ---

if (-not (Test-Path -Path $OutputFolder)) {
    New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null
}
$uplinkCsv = Join-Path $OutputFolder "$FilePrefix-Uplinks.csv"
$vmkCsv    = Join-Path $OutputFolder "$FilePrefix-VMkernel.csv"
$pgCsv     = Join-Path $OutputFolder "$FilePrefix-PortGroups.csv"

foreach ($export in @(
        @{ Rows = $uplinkReport; Path = $uplinkCsv; Name = "Uplinks" },
        @{ Rows = $vmkReport;    Path = $vmkCsv;    Name = "VMkernel" },
        @{ Rows = $pgReport;     Path = $pgCsv;     Name = "PortGroups" })) {
    if ($export.Rows.Count -eq 0) {
        Write-Log "$($export.Name): no rows, file not written." "WARN"
        continue
    }
    $export.Rows | Export-Csv -Path $export.Path -NoTypeInformation -Encoding UTF8 -Delimiter ";"
}

$uplinkReport |
    Where-Object { $_.SwitchType -ne "Unused" -or $_.LinkUp } |
    Format-Table VMHost, Vmnic, LinkUp, SpeedMb, Switch, Uplink, NeighborSource, NeighborSwitch, NeighborPort -AutoSize |
    Out-String | Write-Host

$noNeighbor = @($uplinkReport | Where-Object { $_.LinkUp -and -not $_.NeighborSource })

Write-Log "===== SUMMARY =====" "SUCCESS"
Write-Log "Hosts processed     : $($vmHosts.Count - $skipped.Count)" "SUCCESS"
if ($skipped.Count -gt 0) {
    Write-Log "Hosts skipped       : $($skipped.Count) ($($skipped -join ', '))" "WARN"
}
Write-Log "vmnics              : $($uplinkReport.Count) ($(@($uplinkReport | Where-Object { $_.LinkUp }).Count) link up)" "SUCCESS"
Write-Log "VMkernel adapters   : $($vmkReport.Count)" "SUCCESS"
Write-Log "Distributed PGs     : $($pgReport.Count) on $($vdsInScope.Count) VDS" "SUCCESS"
if ($noNeighbor.Count -gt 0) {
    Write-Log "Link up without CDP/LLDP neighbor: $($noNeighbor.Count) vmnic(s). Check the VDS discovery protocol (Listen/Both) and the physical switch config." "WARN"
}
foreach ($f in @($uplinkCsv, $vmkCsv, $pgCsv)) {
    if (Test-Path $f) { Write-Log "Report              : $(Resolve-Path $f)" "SUCCESS" }
}

#endregion

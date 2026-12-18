<#
.SYNOPSIS
    Draws the vSAN low level design (LLD) of every cluster collected by Get-VsanClusterMap.ps1:
    one interactive HTML page and one draw.io file per cluster. Works offline, from the CSV files.

.DESCRIPTION
    Input: the CSV reports of Get-VsanClusterMap.ps1 (<prefix>-VsanClusters.csv, -VsanHosts.csv,
    -VsanDisks.csv, -VsanNetwork.csv, -VsanPolicies.csv). No connection to vCenter is needed.

    One view per cluster (vSAN lives inside a cluster). The drawing shows:
      - the sites / fault domains side by side (stretched: preferred site, secondary site;
        standard cluster with fault domains: one box per fault domain), the witness above
        with its link to each site (stretched cluster and 2-node)
      - the hosts as rack servers with the vendor brand (color band + name), model and ESXi
        version. Identical hosts are drawn once as "Standard node xN"
      - the vSAN disks: ESA storage pool or OSA disk groups (cache + capacity), with the
        number of disks and their size; when there are many disks, the first ones are drawn
        and the rest is counted (+N)
      - the vSAN VMkernel adapter of each host (vmk, active uplinks and speed, MTU)
      - the host network on ONE row: every group of uplinks side by side with its speed,
        its services (Management, vMotion, vSAN, witness...) and the switches seen behind it
        through CDP / LLDP
      - the vSAN datastore banner: type, raw capacity, reserve, usable capacity, features
        (deduplication, compression, encryption, file service...) and policies in use
      - a compute-only cluster that mounts the vSAN datastore of another cluster (vSAN HCI
        Mesh / datastore sharing) is drawn with its hosts and vSAN network, and a banner of
        the remote datastore (server cluster, its capacity and features); the server cluster
        lists the clusters that mount its datastore

    The HTML page has filters: hosts (standard nodes / every host / first N), site,
    capacity view (policies in use first, then RAID-1, RAID-5, RAID-6, all stretched when the
    cluster is stretched), unit (TB / TiB) and traffic highlight. Zoom and pan as in the
    network LLD. Tabs link the pages of the other clusters of the same run.
    Under the drawing: checks (warnings) and the table of hosts and disks.

    The draw.io file holds the default view (standard nodes, every site, policy in use, TB).
    Open it in draw.io (desktop or app.diagrams.net); File > Export as > VSDX gives a Visio file.

    Capacity: the "usable" figures of the RAID views are estimates: (raw - reserve) x
    protection factor, with reserve = 10 % operations reserve + one host (host rebuild
    reserve, from 4 hosts; one host per site when stretched). For the policies in use, the
    what-if capacity computed by vCenter is shown when it was collected.

.PARAMETER InputPath
    Prefix of the CSV files (for example C:\Reports\wld01 for C:\Reports\wld01-VsanClusters.csv),
    or a folder that holds one set of reports. Default: current folder.

.PARAMETER ClusterName
    Draw only these clusters (wildcards accepted). Default: every cluster of the reports.

.PARAMETER MaxDisksShown
    Number of disk icons drawn per host before "+N". Default 8.

.PARAMETER Format
    Html, DrawIo or both (default).

.PARAMETER OutputFolder
    Folder for the diagrams. Default: folder of the input files.

.PARAMETER PassThru
    Return one object per cluster (Cluster, Architecture, Mode, Hosts, Vendors, File, Warnings,
    Findings, Html, DrawIo), used by Get-VcfNetworkMap.ps1 for its index page and tabs.

.EXAMPLE
    .\New-VsanLldDiagram.ps1 -InputPath C:\Reports\wld01

    One HTML page and one draw.io file per vSAN cluster in C:\Reports.

.EXAMPLE
    .\New-VsanLldDiagram.ps1 -InputPath C:\Reports\wld01 -ClusterName "wld01-cl01" -Format Html -MaxDisksShown 12

    One cluster, HTML only, up to 12 disk icons per host.

.EXAMPLE
    .\Get-VsanClusterMap.ps1 -vCenterServer vcenter.example.local -OutputFolder C:\Reports -FilePrefix vc01
    .\New-VsanLldDiagram.ps1 -InputPath C:\Reports\vc01

    Collect every vSAN cluster of a vCenter, then draw them (offline).

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.2.1
    Changelog:
      1.2.1 (2026-12-18) - Remote vSAN datastore clearly marked: teal banner with a dashed white
                           border and a "REMOTE DATASTORE" badge, dashed disk area on the hosts.
                           Two levels of tabs when run by Get-VcfNetworkMap: one tab per domain,
                           then the clusters of the domain.
      1.2.0 (2026-12-18) - Remote vSAN datastores (HCI Mesh / datastore sharing): a compute-only
                           cluster gets its own view (hosts and vSAN network, no disk, banner of
                           the remote datastore with the capacity and features of the server
                           cluster, MTU check against the server); the server cluster lists the
                           clusters that mount its datastore. Tabs sorted by name and ready to be
                           regrouped by Get-VcfNetworkMap (Index, Management, then VI domains).
      1.1.0 (2026-12-17) - Usage bar (total, used, free) with the warning / error thresholds of the
                           vSAN capacity view; vSAN health tests in yellow / red first in the
                           checks; switches stacked one per line with their short name (readable).
      1.0.1 (2026-12-17) - Fix: "No cluster to draw" on Windows PowerShell 5.1 when the reports hold
                           one vSAN cluster (one CSV row has no Count in 5.1).
      1.0.0 (2026-12-17) - First version: one view per cluster (HTML + draw.io), sites / fault
                           domains side by side with the witness above, vendor branded hosts,
                           standard node grouping, ESA storage pool / OSA disk groups, host
                           network on one row, datastore banner with capacity views per RAID
                           and policies in use, TB / TiB, filters, checks.

    Windows PowerShell 5.1 or PowerShell 7+. No module needed (offline).
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false, Position = 0)]
    [string]$InputPath = ".",

    [Parameter(Mandatory = $false)]
    [string[]]$ClusterName,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 64)]
    [int]$MaxDisksShown = 8,

    [Parameter(Mandatory = $false)]
    [ValidateSet("Html", "DrawIo")]
    [string[]]$Format = @("Html", "DrawIo"),

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder,

    [Parameter(Mandatory = $false)]
    [switch]$PassThru
)

$ScriptVersion = "1.2.1"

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

function Import-DelimitedFile {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return @() }
    $first = Get-Content -Path $Path -TotalCount 1 -Encoding UTF8
    $delim = if ($first -match ';') { ';' } else { ',' }
    return @(Import-Csv -Path $Path -Delimiter $delim -Encoding UTF8)
}

function ConvertTo-XmlText {
    param([string]$Text)
    return [System.Security.SecurityElement]::Escape("$Text")
}

function Write-Utf8File {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function ConvertTo-Number {
    param($Value)
    $d = 0.0
    if ([double]::TryParse(("$Value" -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return 0.0
}

# 100000 -> "100G", 25000 -> "25G", 1000 -> "1G", 100 -> "100M"
function Get-SpeedText {
    param([double]$Mb)
    if ($Mb -le 0) { return "down" }
    if ($Mb -ge 1000) { return "$([math]::Round($Mb / 1000, 1))G" }
    return "$([math]::Round($Mb))M"
}

# "6992.5" GB -> "6.99 TB" (decimal, as sold)
function Get-DiskText {
    param([double]$Gb)
    if ($Gb -ge 1000) { return "$([math]::Round($Gb / 1000, 2).ToString([System.Globalization.CultureInfo]::InvariantCulture)) TB" }
    return "$([math]::Round($Gb)) GB"
}

$ServiceLabel = @{
    management = 'MGMT'; vmotion = 'vMotion'; vsan = 'vSAN'; vsanWitness = 'vSAN witness'
    faultToleranceLogging = 'FT'; vSphereReplication = 'vSR'; vSphereReplicationNFC = 'vSR NFC'
    vSphereProvisioning = 'Provisioning'; nvmeTcp = 'NVMe/TCP'; nvmeRdma = 'NVMe/RDMA'; vSphereBackupNFC = 'Backup NFC'
}

#endregion

#region --- Vendors ---

# Server vendor from the Vendor / Model columns. Approximate brand colors: edit to adjust.
$VendorTable = @(
    @{ Name = 'Dell';       Label = 'DELL';       Color = '#0076CE'; Match = 'dell|vxrail|poweredge' }
    @{ Name = 'HPE';        Label = 'HPE';        Color = '#01A982'; Match = 'hpe|hewlett|proliant|synergy' }
    @{ Name = 'Lenovo';     Label = 'Lenovo';     Color = '#E2231A'; Match = 'lenovo|thinkagile|thinksystem' }
    @{ Name = 'Cisco';      Label = 'CISCO';      Color = '#049FD9'; Match = 'cisco|ucs' }
    @{ Name = 'Fujitsu';    Label = 'FUJITSU';    Color = '#E60012'; Match = 'fujitsu|primergy' }
    @{ Name = 'Supermicro'; Label = 'SUPERMICRO'; Color = '#1D4F91'; Match = 'supermicro|super micro' }
    @{ Name = 'Huawei';     Label = 'HUAWEI';     Color = '#C7000B'; Match = 'huawei|xfusion' }
    @{ Name = 'Inspur';     Label = 'INSPUR';     Color = '#0068B7'; Match = 'inspur' }
    @{ Name = 'Hitachi';    Label = 'HITACHI';    Color = '#CC0000'; Match = 'hitachi' }
    @{ Name = 'Intel';      Label = 'INTEL';      Color = '#0071C5'; Match = 'intel' }
    @{ Name = 'VMware';     Label = 'VMware';     Color = '#717074'; Match = 'vmware' }
)

function Get-ServerVendor {
    param([string]$Vendor, [string]$Model)
    $t = "$Vendor $Model"
    foreach ($v in $VendorTable) {
        if ($t -match "(?i)$($v.Match)") { return [ordered]@{ n = $v.Name; t = $v.Label; c = $v.Color } }
    }
    $first = ("$Vendor".Trim() -split '[\s,]')[0]
    if (-not $first) { $first = "Server" }
    return [ordered]@{ n = $first; t = $first.ToUpper(); c = '#5B6B7C' }
}

#endregion

#region --- Capacity ---

# Protection factor (usable / raw) of a local protection, for a number of hosts
function Get-LocalFactor {
    param([string]$Raid, [bool]$Esa, [int]$Hosts)
    switch ($Raid) {
        'RAID-1' { if ($Hosts -ge 3) { return @{ f = 0.5; l = 'RAID-1 (FTT 1)' } } return @{ f = 0; why = 'needs 3 hosts' } }
        'RAID-5' {
            if ($Esa) {
                if ($Hosts -ge 6) { return @{ f = 0.8; l = 'RAID-5 (4+1)' } }
                if ($Hosts -ge 3) { return @{ f = 2 / 3; l = 'RAID-5 (2+1)' } }
                return @{ f = 0; why = 'needs 3 hosts' }
            }
            if ($Hosts -ge 4) { return @{ f = 0.75; l = 'RAID-5 (3+1)' } }
            return @{ f = 0; why = 'needs 4 hosts' }
        }
        'RAID-6' { if ($Hosts -ge 6) { return @{ f = 2 / 3; l = 'RAID-6 (4+2)' } } return @{ f = 0; why = 'needs 6 hosts' } }
    }
    return @{ f = 0; why = 'unknown' }
}

# Factor of a policy from its readable protection (Get-VsanClusterMap Protection column)
function Get-PolicyFactor {
    param([string]$Protection, [bool]$Esa, [int]$HostsPerSite)
    $site = if ($Protection -match 'site mirroring' -and $Protection -notmatch 'no site mirroring') { 0.5 } else { 1 }
    if ($Protection -match 'no protection') { return $site }
    if ($Protection -match 'RAID-6') { return $site * 2 / 3 }
    if ($Protection -match 'RAID-5') { return $site * $(if ($Esa -and $HostsPerSite -ge 6) { 0.8 } elseif ($Esa) { 2 / 3 } else { 0.75 }) }
    $m = [regex]::Match($Protection, 'FTT\s?(\d)')
    $ftt = if ($m.Success) { [int]$m.Groups[1].Value } else { 1 }
    return $site / ($ftt + 1)
}

#endregion

#region --- Input ---

$prefix = $InputPath
if (Test-Path $InputPath -PathType Container) {
    $found = @(Get-ChildItem -Path $InputPath -Filter "*-VsanClusters.csv" | Sort-Object LastWriteTime -Descending)
    if (-not $found.Count) {
        Write-Log "No *-VsanClusters.csv in $InputPath. Run Get-VsanClusterMap.ps1 first." "ERROR"
        exit 1
    }
    if ($found.Count -gt 1) { Write-Log "$($found.Count) sets of reports in $InputPath, using the newest: $($found[0].Name)" "WARN" }
    $prefix = $found[0].FullName -replace '-VsanClusters\.csv$', ''
}
if (-not (Test-Path "$prefix-VsanClusters.csv")) {
    Write-Log "No $prefix-VsanClusters.csv. Run Get-VsanClusterMap.ps1 first." "ERROR"
    exit 1
}
$inClusters = @(Import-DelimitedFile "$prefix-VsanClusters.csv")
$inHosts    = @(Import-DelimitedFile "$prefix-VsanHosts.csv")
$inDisks    = @(Import-DelimitedFile "$prefix-VsanDisks.csv")
$inNet      = @(Import-DelimitedFile "$prefix-VsanNetwork.csv")
$inPolicies = @(Import-DelimitedFile "$prefix-VsanPolicies.csv")
$inHealth   = @(Import-DelimitedFile "$prefix-VsanHealth.csv")
$allClusterRows = $inClusters
if ($ClusterName) { $inClusters = @($inClusters | Where-Object { $n = $_.Cluster; @($ClusterName | Where-Object { $n -like $_ }).Count -gt 0 }) }
if (-not $inClusters.Count) {
    Write-Log "No cluster to draw." "WARN"
    exit 0
}
if (-not $OutputFolder) { $OutputFolder = Split-Path -Parent ([System.IO.Path]::GetFullPath($prefix)) }
if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
$filePrefix = Split-Path -Leaf $prefix
$safeName = { param([string]$Name) $Name -replace '[\\/:*?"<>|\s]', '_' }

#endregion

#region --- Model per cluster ---

$models = [System.Collections.Generic.List[object]]::new()
foreach ($c in $inClusters) {
    $cName = $c.Cluster
    $esa = $c.Architecture -eq 'ESA'
    $mode = "$($c.Mode)"
    # Remote vSAN datastores (HCI Mesh / datastore sharing): client side and server side
    $co = $mode -eq 'Compute only'
    $remotes = @("$($c.RemoteDatastores)" -split '\|' | Where-Object { $_ } | ForEach-Object { $pp = $_ -split '@', 2; [ordered]@{ ds = $pp[0]; owner = $(if ($pp.Count -gt 1) { $pp[1] } else { "" }) } })
    $ownerRow = $null
    if ($co -and $remotes.Count -and $remotes[0].owner) { $ownerRow = $allClusterRows | Where-Object { $_.Cluster -eq $remotes[0].owner } | Select-Object -First 1 }
    if ($co -and $ownerRow) { $esa = $ownerRow.Architecture -eq 'ESA' }
    $capRow = if ($co) { $ownerRow } else { $c }
    $drawnFile = { param([string]$Name) if (@($inClusters | Where-Object { $_.Cluster -eq $Name }).Count) { "$filePrefix-$(& $safeName $Name)-vSAN-LLD" } else { "" } }
    $clients = @("$($c.RemoteClients)" -split '\|' | Where-Object { $_ } | ForEach-Object {
        $cn = $_; $cr = $allClusterRows | Where-Object { $_.Cluster -eq $cn } | Select-Object -First 1
        [ordered]@{ id = $cn; h = $(if ($cr) { $cr.Hosts } else { "" }); f = (& $drawnFile $cn) }
    })
    $findings = [System.Collections.Generic.List[object]]::new()
    $addFinding = { param([string]$Level, [string]$Title, [string]$Text) $findings.Add([ordered]@{ l = $Level; t = $Title; x = $Text }) }

    $hostRows = @($inHosts | Where-Object { $_.Cluster -eq $cName })
    $dataRows = @($hostRows | Where-Object { $_.Role -ne 'Witness' })
    $witRow   = $hostRows | Where-Object { $_.Role -eq 'Witness' } | Select-Object -First 1

    # --- Hosts ---
    $hostList = [System.Collections.Generic.List[object]]::new()
    foreach ($hr in ($dataRows + @($witRow | Where-Object { $_ }))) {
        $disks = @($inDisks | Where-Object { $_.Cluster -eq $cName -and $_.VMHost -eq $hr.VMHost })
        $capDisks = @($disks | Where-Object { $_.Tier -ne 'Cache' })
        $nvme = @($disks | Where-Object { $_.Device -match '(?i)nvme|^eui\.' }).Count -gt 0
        $dg = @()
        if (@($disks | Where-Object { $_.Tier -eq 'Cache' }).Count) {
            $dg = @($disks | Group-Object DiskGroup | Sort-Object Name | ForEach-Object {
                $cache = $_.Group | Where-Object { $_.Tier -eq 'Cache' } | Select-Object -First 1
                [ordered]@{
                    n = $_.Name
                    cache = if ($cache) { [math]::Round((ConvertTo-Number $cache.SizeGB) / 1000, 2) } else { 0 }
                    cm = if ($cache) { "$($cache.Vendor) $($cache.Model)".Trim() } else { "" }
                    cap = @($_.Group | Where-Object { $_.Tier -eq 'Capacity' } | ForEach-Object { [math]::Round((ConvertTo-Number $_.SizeGB) / 1000, 2) })
                }
            })
        }
        $sizes = @($capDisks | ForEach-Object { ConvertTo-Number $_.SizeGB })
        $rawTb = [math]::Round((($sizes | Measure-Object -Sum).Sum) / 1000, 3)
        $bySize = @($capDisks | Group-Object { Get-DiskText (ConvertTo-Number $_.SizeGB) } | Sort-Object Count -Descending)
        $diskText = (@($bySize | ForEach-Object { "$($_.Count) × $($_.Name)" }) -join ' + ')
        $diskSig = if ($dg.Count) { "$($dg.Count)DG|" + (@($dg | ForEach-Object { "$($_.cache)+$(@($_.cap).Count)x$((@($_.cap) | Select-Object -First 1))" }) -join ',') } else { $diskText }
        $models_disk = @($capDisks | ForEach-Object { "$($_.Vendor) $($_.Model)".Trim() } | Sort-Object -Unique)

        $vmks = @($inNet | Where-Object { $_.Cluster -eq $cName -and $_.VMHost -eq $hr.VMHost } | ForEach-Object {
            $spd = @("$($_.ActiveSpeedMb)" -split ',' | Where-Object { $_ -ne '' } | ForEach-Object { ConvertTo-Number $_ })
            $act = @("$($_.ActiveNics)" -split ',' | Where-Object { $_ })
            $sby = @("$($_.StandbyNics)" -split ',' | Where-Object { $_ })
            $nb = @{}
            foreach ($pair in (@("$($_.ActiveNeighbors)" -split '\|') + @("$($_.StandbyNeighbors)" -split '\|'))) {
                if ($pair -match '^([^=]+)=(.*)$' -and $Matches[2]) { $nb[$Matches[1]] = $Matches[2] }
            }
            [ordered]@{
                vmk = $_.Vmk; svc = @("$($_.Services)" -split ',' | Where-Object { $_ }); ip = $_.IP; mtu = $_.Mtu
                sw = $_.Switch; pg = $_.PortGroup; act = $act; sby = $sby
                spd = $(if ($spd.Count) { ($spd | Measure-Object -Minimum).Minimum } else { 0 }); nb = $nb
            }
        })
        $vsanVmk = $vmks | Where-Object { $_.svc -contains 'vsan' } | Select-Object -First 1
        $vsanText = if ($vsanVmk) {
            "$($vsanVmk.vmk) · $(@($vsanVmk.act).Count) × $(Get-SpeedText $vsanVmk.spd)$(if (@($vsanVmk.sby).Count) { " + $(@($vsanVmk.sby).Count) standby" }) · MTU $($vsanVmk.mtu)"
        } else { "" }
        $vendor = Get-ServerVendor $hr.Vendor $hr.Model
        $hostList.Add([ordered]@{
            name = $hr.VMHost; role = $hr.Role; fd = $hr.FaultDomain; vendor = $vendor; model = $hr.Model; serial = $hr.Serial
            esxi = $hr.EsxiVersion; build = $hr.EsxiBuild; state = $hr.State; cpu = $hr.CpuSockets; mem = $hr.MemoryGB
            dg = $dg; disks = $capDisks.Count; diskText = $diskText; nvme = $nvme; raw = $rawTb; diskModels = ($models_disk -join ', ')
            sizes = @($sizes | ForEach-Object { [math]::Round($_ / 1000, 2) })
            vmks = $vmks; vsan = $vsanText; sig = "$($vendor.n)|$($hr.Model)|$diskSig|$vsanText"
        })
    }
    $dataHosts = @($hostList | Where-Object { $_.role -ne 'Witness' })
    $witHost = $hostList | Where-Object { $_.role -eq 'Witness' } | Select-Object -First 1

    # --- Zones (sites / fault domains) ---
    $fds = @($dataHosts | ForEach-Object { $_.fd } | Where-Object { $_ } | Sort-Object -Unique)
    $zoneOf = { param($HostItem) if ($mode -eq '2-node' -or $fds.Count -lt 2) { 'cluster' } else { if ($HostItem.fd) { $HostItem.fd } else { '(no fault domain)' } } }
    $zoneNames = @($dataHosts | ForEach-Object { & $zoneOf $_ } | Sort-Object -Unique)
    if ($c.PreferredFaultDomain -and $zoneNames -contains $c.PreferredFaultDomain) { $zoneNames = @($c.PreferredFaultDomain) + @($zoneNames | Where-Object { $_ -ne $c.PreferredFaultDomain }) }
    $zones = foreach ($zn in $zoneNames) {
        $zh = @($dataHosts | Where-Object { (& $zoneOf $_) -eq $zn })
        foreach ($h1 in $zh) { $h1.zone = $zn }
        $role = if ($mode -eq 'Stretched') { if ($zn -eq $c.PreferredFaultDomain) { 'preferred site' } else { 'secondary site' } }
                elseif ($mode -eq '2-node') { '2-node' }
                elseif ($zn -eq 'cluster') { if ($co) { 'compute only, vSAN client' } else { 'vSAN cluster' } } else { 'fault domain' }
        $title = if ($zn -eq 'cluster') { $cName } else { $zn }
        # Network slots, from the first host of the zone: one slot per set of uplinks
        $slots = [System.Collections.Generic.List[object]]::new()
        $ref = $zh | Select-Object -First 1
        foreach ($v in @($ref.vmks | Where-Object { @($_.svc).Count -and @($_.act).Count })) {
            $key = "$(@($v.act) -join ',')|$(@($v.sby) -join ',')"
            $slot = $slots | Where-Object { $_.key -eq $key } | Select-Object -First 1
            if (-not $slot) {
                $slot = [ordered]@{ key = $key; n = @($v.act).Count; sb = @($v.sby).Count; spd = $v.spd; svc = [System.Collections.Generic.List[string]]::new(); vmks = [System.Collections.Generic.List[string]]::new(); nics = @($v.act) + @($v.sby); k = 'mgmt'; sw = @() }
                $slots.Add($slot)
            }
            $slot.vmks.Add($v.vmk)
            foreach ($s in $v.svc) { $lbl = if ($ServiceLabel.ContainsKey($s)) { $ServiceLabel[$s] } else { $s }; if (-not $slot.svc.Contains($lbl)) { $slot.svc.Add($lbl) } }
        }
        foreach ($slot in $slots) {
            if ($slot.svc -contains 'vSAN') { $slot.k = 'vsan' } elseif ($slot.svc -contains 'vSAN witness') { $slot.k = 'wit' }
            $names = foreach ($h2 in $zh) { foreach ($v2 in $h2.vmks) { foreach ($nic in $slot.nics) { if ($v2.nb.ContainsKey($nic)) { ($v2.nb[$nic] -split ' ')[0] } } } }
            $slot.sw = @($names | Where-Object { $_ } | Sort-Object -Unique)
            $slot.svc = @($slot.svc); $slot.vmks = @($slot.vmks)
        }
        [ordered]@{ n = $zn; title = $title; r = $role; fd = $(if ($zn -ne 'cluster') { $zn } else { "" }); hosts = @($zh | ForEach-Object { $_.name }); slots = @($slots) }
    }
    $zones = @($zones)

    # --- Capacity views ---
    $hostsPerSite = if ($mode -eq 'Stretched') { (@($zones | ForEach-Object { @($_.hosts).Count }) | Measure-Object -Minimum).Minimum } else { $dataHosts.Count }
    $raw = [math]::Round((($dataHosts | ForEach-Object { $_.raw }) | Measure-Object -Sum).Sum, 3)
    $biggest = (($dataHosts | ForEach-Object { $_.raw }) | Measure-Object -Maximum).Maximum
    $rebuild = if ($mode -eq 'Stretched') { $biggest * $zones.Count } elseif ($dataHosts.Count -ge 4) { $biggest } else { 0 }
    $reserve = [math]::Round(0.1 * $raw + $rebuild, 3)
    $views = [System.Collections.Generic.List[object]]::new()
    foreach ($p in @($inPolicies | Where-Object { $_.Cluster -eq $cName })) {
        $views.Add([ordered]@{
            k = "p$($views.Count)"; l = $p.Policy; use = $true; vms = [int](ConvertTo-Number $p.VmCount); prot = $p.Protection
            f = (Get-PolicyFactor $p.Protection $esa $hostsPerSite)
            wt = $(if ($p.WhatIfTotalGB) { (ConvertTo-Number $p.WhatIfTotalGB) / 1000 } else { $null })
            wf = $(if ($p.WhatIfFreeGB) { (ConvertTo-Number $p.WhatIfFreeGB) / 1000 } else { $null })
        })
    }
    foreach ($raid in @('RAID-1', 'RAID-5', 'RAID-6')) {
        if ($mode -eq '2-node') {
            $lf = if ($raid -eq 'RAID-1') { @{ f = 0.5; l = 'RAID-1 (2-node)' } } else { @{ f = 0; why = 'not possible on a 2-node cluster' } }
            $views.Add([ordered]@{ k = $raid; l = $(if ($lf.l) { $lf.l } else { $raid }); f = $lf.f; why = $lf.why; use = $false })
            continue
        }
        $lf = Get-LocalFactor $raid $esa $hostsPerSite
        if ($mode -eq 'Stretched') {
            $views.Add([ordered]@{ k = $raid; l = "Stretched + local $(if ($lf.l) { $lf.l } else { $raid })"; f = $lf.f * 0.5; why = $(if ($lf.why) { "$($lf.why) per site" }); use = $false })
        } else {
            $views.Add([ordered]@{ k = $raid; l = $(if ($lf.l) { $lf.l } else { $raid }); f = $lf.f; why = $lf.why; use = $false })
        }
    }

    if ($co) {
        $views.Clear()
        $views.Add([ordered]@{ k = 'remote'; l = 'Remote vSAN datastore'; f = 0; why = 'capacity of the server cluster'; use = $false })
    }

    # --- Features (of the server cluster for a compute-only cluster) ---
    $fr = if ($co -and $ownerRow) { $ownerRow } elseif ($co) { [PSCustomObject]@{} } else { $c }
    $feat = [System.Collections.Generic.List[object]]::new()
    if ($esa) {
        $feat.Add(@('Compression', ($fr.Compression -eq 'Yes')))
        $feat.Add(@('Global deduplication', ($fr.Deduplication -eq 'Yes')))
    } else {
        $feat.Add(@('Deduplication and compression', ($fr.Deduplication -eq 'Yes')))
        if ($fr.Deduplication -ne 'Yes') { $feat.Add(@('Compression only', ($fr.Compression -eq 'Yes'))) }
    }
    $feat.Add(@("Encryption at rest$(if ($fr.Kms) { " (KMS $($fr.Kms))" })", ($fr.Encryption -eq 'Yes')))
    $feat.Add(@('Data-in-transit encryption', ($fr.DataInTransitEncryption -eq 'Yes')))
    $feat.Add(@('File service', ($fr.FileService -eq 'Yes')))
    if ($fr.StorageCluster -eq 'Yes') { $feat.Add(@('vSAN storage cluster', $true)) }

    # --- Checks ---
    if ($mode -eq 'Standard' -and $dataHosts.Count -lt 3) { & $addFinding 'warn' 'Too few hosts' "$($dataHosts.Count) host(s): a standard vSAN cluster needs 3 hosts (4 to rebuild after a host failure)." }
    $counts = @(if (-not $co) { $dataHosts | Group-Object { $_.disks } })
    if ($counts.Count -gt 1) {
        $major = ($counts | Sort-Object Count -Descending | Select-Object -First 1).Name
        $odd = @($dataHosts | Where-Object { "$($_.disks)" -ne $major } | ForEach-Object { "$($_.name): $($_.disks)" })
        & $addFinding 'warn' 'Disk count differs between hosts' "Most hosts have $major capacity disks. Different: $($odd -join ', ') (disk missing, failed or not claimed?)."
        foreach ($h3 in $dataHosts) { if ("$($h3.disks)" -ne $major) { $h3.note = "$(if ($h3.disks -lt [int]$major) { [int]$major - $h3.disks } else { $h3.disks - [int]$major }) disk(s) $(if ($h3.disks -lt [int]$major) { 'missing' } else { 'more' })" } }
    } elseif ($dataHosts.Count -and -not $co) { & $addFinding 'ok' 'Same disk count on every host' "$($dataHosts[0].disks) capacity disks per host." }
    $allSizes = @(if (-not $co) { $dataHosts | ForEach-Object { $_.sizes } | Sort-Object -Unique })
    if ($allSizes.Count -gt 1) { & $addFinding 'warn' 'Mixed disk sizes' "Capacity disks of $(($allSizes | ForEach-Object { "$_ TB" }) -join ', ') in the cluster: the usable capacity depends on the smallest hosts." }
    $hwSet = @($dataHosts | ForEach-Object { "$($_.vendor.n) $($_.model)" } | Sort-Object -Unique)
    if ($hwSet.Count -gt 1) { & $addFinding 'warn' 'Different server models' ($hwSet -join ', ') }
    $verSet = @($dataHosts | ForEach-Object { "$($_.esxi) $($_.build)".Trim() } | Sort-Object -Unique)
    if ($verSet.Count -gt 1) { & $addFinding 'warn' 'Different ESXi builds' ($verSet -join ', ') }
    $down = @($dataHosts | Where-Object { $_.state -and $_.state -ne 'connected' -and $_.state -ne 'Connected' } | ForEach-Object { "$($_.name) ($($_.state))" })
    if ($down.Count) { & $addFinding 'warn' 'Hosts not in service' ($down -join ', ') }
    $noVsan = @($dataHosts | Where-Object { -not $_.vsan } | ForEach-Object { $_.name })
    if ($noVsan.Count) { & $addFinding 'warn' 'No vSAN VMkernel adapter' ($noVsan -join ', ') }
    $vv = @($dataHosts | ForEach-Object { $_.vmks | Where-Object { $_.svc -contains 'vsan' } | Select-Object -First 1 } | Where-Object { $_ })
    $mtus = @($vv | ForEach-Object { "$($_.mtu)" } | Sort-Object -Unique)
    if ($mtus.Count -gt 1) { & $addFinding 'warn' 'vSAN MTU differs between hosts' "MTU $($mtus -join ', ') on the vSAN VMkernel adapters." }
    $minSpd = ($vv | ForEach-Object { $_.spd } | Measure-Object -Minimum).Minimum
    if ($vv.Count) {
        if ($esa -and $minSpd -lt 25000) { & $addFinding 'warn' 'vSAN bandwidth below 25G' "Slowest vSAN uplink: $(Get-SpeedText $minSpd). vSAN ESA needs 25 Gbps or more (10 Gbps only for the ESA-AF-0 ReadyNode profile)." }
        elseif (-not $esa -and $minSpd -lt 10000) { & $addFinding 'warn' 'vSAN bandwidth below 10G' "Slowest vSAN uplink: $(Get-SpeedText $minSpd). vSAN OSA all-flash needs 10 Gbps or more." }
        else { & $addFinding 'ok' 'vSAN bandwidth' "Slowest vSAN uplink: $(Get-SpeedText $minSpd) on every host." }
        $single = @($dataHosts | Where-Object { $v3 = $_.vmks | Where-Object { $_.svc -contains 'vsan' } | Select-Object -First 1; $v3 -and (@($v3.act).Count + @($v3.sby).Count) -lt 2 } | ForEach-Object { $_.name })
        if ($single.Count) { & $addFinding 'warn' 'vSAN on a single uplink' "No redundancy for vSAN traffic on: $($single -join ', ')." }
    }
    if ($mode -eq 'Stretched') {
        $zc = @($zones | ForEach-Object { "$($_.n): $(@($_.hosts).Count)" })
        if (@($zones | ForEach-Object { @($_.hosts).Count } | Sort-Object -Unique).Count -gt 1) { & $addFinding 'warn' 'Sites unbalanced' "Hosts per site: $($zc -join ', ')." }
        else { & $addFinding 'ok' 'Sites balanced' "Hosts per site: $($zc -join ', ')." }
    }
    if ($mode -in @('Stretched', '2-node') -and -not $witHost) { & $addFinding 'warn' 'Witness not found' 'The witness host was not collected.' }
    $total = 0; $free = 0; $warnGb = 0; $errGb = 0
    if ($capRow) {
        $total = ConvertTo-Number $capRow.TotalGB; $free = ConvertTo-Number $capRow.FreeGB
        $warnGb = ConvertTo-Number $capRow.WarningThresholdGB; $errGb = ConvertTo-Number $capRow.ErrorThresholdGB
    }
    if ($co) {
        foreach ($rm in $remotes) { & $addFinding 'ok' 'Remote vSAN datastore' "Compute-only cluster (vSAN HCI Mesh / datastore sharing): uses $($rm.ds) of $(if ($rm.owner) { "cluster $($rm.owner)" } else { 'a cluster of another vCenter (or not collected)' }). No local vSAN disk." }
        if ($ownerRow) {
            $srvMtu = @($inNet | Where-Object { $_.Cluster -eq $ownerRow.Cluster -and @("$($_.Services)" -split ',') -contains 'vsan' } | ForEach-Object { "$($_.Mtu)" } | Sort-Object -Unique)
            $cliMtu = @($dataHosts | ForEach-Object { $_.vmks | Where-Object { $_.svc -contains 'vsan' } | ForEach-Object { "$($_.mtu)" } } | Sort-Object -Unique)
            if ($srvMtu.Count -and $cliMtu.Count -and (Compare-Object $srvMtu $cliMtu)) { & $addFinding 'warn' 'vSAN MTU differs from the server cluster' "MTU $($cliMtu -join ', ') here, $($srvMtu -join ', ') on $($ownerRow.Cluster): vSAN traffic between client and server needs the same MTU end to end." }
            elseif ($srvMtu.Count -and $cliMtu.Count) { & $addFinding 'ok' 'Same vSAN MTU as the server cluster' "MTU $($cliMtu -join ', ')." }
        }
    }
    if ($clients.Count) { & $addFinding 'ok' 'Shared vSAN datastore' "Also mounted by: $(@($clients | ForEach-Object { "$($_.id)$(if ($_.h) { " ($($_.h) hosts)" })" }) -join ', ') (vSAN HCI Mesh / datastore sharing). Their VMs use this capacity." }
    if ($total -gt 0 -and -not $co) {
        $usedGb = $total - $free
        $pct = [math]::Round(100 * $usedGb / $total)
        if ($errGb -gt 0 -and $usedGb -ge $errGb) { & $addFinding 'warn' 'Above the vSAN error threshold' "$pct % used ($([math]::Round($usedGb / 1000, 1)) TB): above the error threshold of the vSAN capacity view ($([math]::Round($errGb / 1000, 1)) TB)." }
        elseif ($warnGb -gt 0 -and $usedGb -ge $warnGb) { & $addFinding 'warn' 'Above the vSAN warning threshold' "$pct % used ($([math]::Round($usedGb / 1000, 1)) TB): above the warning threshold of the vSAN capacity view ($([math]::Round($warnGb / 1000, 1)) TB)." }
        elseif ($warnGb -gt 0) { & $addFinding 'ok' 'Below the vSAN warning threshold' "$pct % used, warning at $([math]::Round($warnGb / 1000, 1)) TB, error at $([math]::Round($errGb / 1000, 1)) TB$(if ($c.CustomThreshold -eq 'Yes') { ' (custom thresholds)' })." }
        elseif ($pct -ge 70) { & $addFinding 'warn' 'vSAN datastore filling up' "$pct % used: keep free space for rebuilds and policy changes (reserve)." }
        else { & $addFinding 'ok' 'Free capacity' "$pct % of the vSAN datastore used." }
    }
    # vSAN Skyline health: last results cached in vCenter, yellow and red tests first in the checks
    $healthBad = @($inHealth | Where-Object { $_.Cluster -eq $cName -and $_.Health -in @('red', 'yellow') } | Sort-Object { if ($_.Health -eq 'red') { 0 } else { 1 } }, Group, Test)
    $healthFinds = @($healthBad | ForEach-Object { [ordered]@{ l = 'warn'; t = "vSAN health: $($_.Test)"; x = "$($_.Group) · $($_.Health.ToUpper()) (last result in the vSAN health service)"; h = $_.Health } })
    $healthAll = @($inHealth | Where-Object { $_.Cluster -eq $cName })
    if ($healthAll.Count -and -not $healthBad.Count) { & $addFinding 'ok' 'vSAN health' "$($healthAll.Count) health tests green." }
    if ($healthFinds.Count) { $all = @($healthFinds) + @($findings); $findings.Clear(); foreach ($f1 in $all) { $findings.Add($f1) } }

    $wTraffic = @($dataHosts | ForEach-Object { $_.vmks | Where-Object { $_.svc -contains 'vsanWitness' } | ForEach-Object { $_.vmk } } | Sort-Object -Unique)
    $witness = $null
    if ($witHost) {
        $wv = @($witHost.vmks | Where-Object { $_.svc -contains 'vsan' -or $_.svc -contains 'vsanWitness' } | Select-Object -First 1)
        $witness = [ordered]@{
            name = $witHost.name; vendor = $witHost.vendor; model = $witHost.model; esxi = $witHost.esxi; fd = $witHost.fd
            appliance = ($witHost.vendor.n -eq 'VMware')
            l1 = $(if ($wv.Count) { "$($wv[0].vmk) vSAN traffic · $(@($wv[0].act).Count) × $(Get-SpeedText $wv[0].spd) · MTU $($wv[0].mtu)" } else { "" })
            link = $(if ($wTraffic.Count) { "witness traffic on $($wTraffic -join ', ') (WTS)" } else { "witness traffic on the vSAN vmk" })
        }
    }

    $models.Add([ordered]@{
        id = $cName; dc = $c.Datacenter; vc = $c.VCenter; vcv = $c.VCenterVersion; arch = $(if ($co) { if ($ownerRow) { $ownerRow.Architecture } else { "" } } else { $c.Architecture }); mode = $mode
        co = $co; owner = $(if ($remotes.Count) { $remotes[0].owner } else { "" }); ownerMode = $(if ($ownerRow) { $ownerRow.Mode } else { "" }); ownerFile = $(if ($co -and $remotes.Count -and $remotes[0].owner) { & $drawnFile $remotes[0].owner } else { "" })
        remotes = @($remotes); clients = @($clients)
        ds = $(if ($co -and $remotes.Count) { $remotes[0].ds } else { $c.Datastore }); total = $total / 1000; free = $free / 1000; ratio = $(if ($capRow) { $capRow.EfficiencyRatio } else { "" })
        warnAt = $warnGb / 1000; errAt = $errGb / 1000; customThr = ($c.CustomThreshold -eq 'Yes'); health = "$($c.OverallHealth)"
        esxi = ($verSet -join ', '); hosts = @($dataHosts); witness = $witness; zones = $zones
        raw = $raw; reserve = $reserve; views = @($views); feat = @($feat); finds = @($findings)
        file = "$filePrefix-$(& $safeName $cName)-vSAN-LLD"
    })
}

#endregion

#region --- HTML template ---

$HtmlTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__TITLE__</title>
<style>
*{box-sizing:border-box;min-width:0}
body{margin:0;font:15px/1.5 "Segoe UI",system-ui,sans-serif;color:#0a2540;background:#fff}
header{background:#0a2540;color:#fff;padding:18px 24px 0}h1{font-weight:300;font-size:30px;margin:0 0 4px}header p{margin:0 0 8px;color:#c9e4f7;font-size:14px}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}.tabs a{font:600 13px "Segoe UI",sans-serif;padding:5px 12px;border-radius:8px 8px 0 0;background:#1d3b5c;color:#c9e4f7;text-decoration:none}.tabs a[aria-current=page]{background:#e8eff6;color:#0a2540}
.tabs small{display:block;font-weight:400;font-size:11px;opacity:.8}
.dtabs{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}.dtabs a{font:600 13.5px "Segoe UI",sans-serif;padding:5px 14px;border-radius:16px;background:#1d3b5c;color:#c9e4f7;text-decoration:none;border:1px solid #33577d}.dtabs a[aria-current=page]{background:#3b78c4;color:#fff;border-color:#3b78c4}.dtabs small{font-weight:400;font-size:11px;opacity:.85;margin-left:6px}
.hp{display:flex;flex-wrap:wrap;gap:8px 18px;align-items:center;padding:10px 24px;background:#e8eff6;border-bottom:1px solid #d8e2ec;font-size:13.5px}
.hp .seg{display:inline-flex;gap:4px;align-items:center;flex-wrap:wrap}.hp b{margin-right:4px}
.hp button{font:600 13px "Segoe UI",sans-serif;min-height:30px;padding:0 11px;border-radius:15px;border:1px solid #9fb6cc;background:#fff;color:#0a2540;cursor:pointer}
.hp button[aria-pressed=true]{background:#0a2540;color:#fff;border-color:#0a2540}.hp button:focus-visible{outline:3px solid #ff5c8a;outline-offset:2px}
.hp input{width:56px;font:inherit;padding:2px 6px;border:1px solid #9fb6cc;border-radius:6px}
.stage{position:relative;background:#f3f6fa;overflow:hidden;border-bottom:1px solid #d8e2ec;touch-action:none;cursor:grab;height:70vh}
.stage.drag{cursor:grabbing}.stage:focus-visible{outline:3px solid #ff5c8a;outline-offset:-3px}
#svg{display:block;width:100%;height:100%;user-select:none}
.zoom{position:absolute;right:12px;top:12px;display:flex;gap:4px;align-items:center;background:#ffffff;border:1px solid #c9d6e3;border-radius:10px;padding:4px;box-shadow:0 2px 8px rgba(10,37,64,.15);cursor:default}
.zoom button{min-width:36px;height:34px;border:0;border-radius:7px;background:#eef3f8;color:#0a2540;font:600 15px "Segoe UI",sans-serif;cursor:pointer;padding:0 10px}
.zoom button:hover{background:#dbe7f3}.zoom button:focus-visible{outline:3px solid #ff5c8a}
.zoom .zp{min-width:52px;text-align:center;font:600 12.5px "Segoe UI",sans-serif;color:#33506e}
.zhint{position:absolute;left:12px;bottom:8px;font-size:12px;color:#6f8aa6;pointer-events:none;background:rgba(243,246,250,.85);padding:1px 6px;border-radius:6px}
main{padding:10px 24px 40px;max-width:1400px}h2{font-size:22px;margin:24px 0 10px}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;padding:5px 8px;border-bottom:1px solid #d8e2ec;vertical-align:top}th{color:#4b6178}
.f{border-left:4px solid #d8e2ec;padding:2px 0 2px 12px;margin:6px 0}.f.warn{border-color:#ff5c8a}.f.ok{border-color:#19c98f}.f b{display:block}
footer{color:#4b6178;font-size:12px;padding:0 24px 30px}svg text{font-family:"Segoe UI",system-ui,sans-serif}
</style></head><body>
<header><h1 id="ttl"></h1><p id="sub"></p><nav class="dtabs" id="dtabs"></nav><nav class="tabs" id="tabs"></nav></header>
<div class="hp" id="hp"></div>
<div class="stage" id="stage"><svg id="svg" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="vSAN diagram"></svg><div class="zoom"><button data-z="out" title="Zoom out (-)" aria-label="Zoom out">&#8722;</button><span class="zp">100%</span><button data-z="in" title="Zoom in (+)" aria-label="Zoom in">+</button><button data-z="width" title="Fit to the window width">Width</button><button data-z="fit" title="Whole diagram (0)">Fit</button><button data-z="one" title="Actual size">1:1</button></div><div class="zhint">Wheel: zoom · drag: pan · double-click: zoom in (Shift: out)</div></div>
<main><h2>Checks</h2><div id="finds"></div>
<h2>Hosts and disks</h2><table><thead><tr><th>Host</th><th>Site / FD</th><th>Vendor</th><th>Model</th><th>Serial</th><th>ESXi</th><th>vSAN disks</th><th>Raw</th><th>vSAN vmk</th></tr></thead><tbody id="tb"></tbody></table>
<h2>Network per host</h2><table><thead><tr><th>Host</th><th>vmk</th><th>Services</th><th>IP</th><th>MTU</th><th>Switch / port group</th><th>Active</th><th>Standby</th><th>Neighbors</th></tr></thead><tbody id="nt"></tbody></table></main>
<footer>__FOOTER__ · Made by <a href="mailto:valentin@vcollin.com">valentin@vcollin.com</a> · &copy; __YEAR__ Valentin Collin</footer>
<script>
{
const M=__MODEL__,NAV=/*NAV*/__NAV__/*NAV*/,YEAR=__YEAR__,MAXD=__MAXD__;
const arr=a=>a==null?[]:Array.isArray(a)?a:[a];
const st={h:'std',s:'all',p:arr(M.views)[0].k,u:'TB',t:null,n:0};
const esc=s=>String(s==null?'':s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const unit=tb=>st.u==='TB'?tb:tb*1e12/2**40;
const fmt=tb=>{const v=unit(tb);return (v>=1000?(v/1000).toFixed(2)+' P':v.toFixed(v<100?1:0)+' ')+st.u.replace(/^T/,v>=1000?'':'T')};
const spd=mb=>!mb?'down':mb>=1000?(Math.round(mb/100)/10)+'G':Math.round(mb)+'M';
const C={vsan:'#19c98f',wit:'#8a4fd0',mgmt:'#3b78c4'};
const svg=document.getElementById('svg'),pz=PZ(svg,document.getElementById('stage'));
const HB={};arr(M.hosts).forEach(h=>HB[h.name]=h);
function server(x,y,w,v,count){let o=`<g><rect x="${x}" y="${y}" width="${w}" height="26" rx="3" fill="#2b2f36" stroke="#111"/><rect x="${x}" y="${y}" width="66" height="26" rx="3" fill="${v.c}"/><text x="${x+33}" y="${y+17.5}" text-anchor="middle" fill="#fff" font-size="${v.t.length>7?9:11.5}" font-weight="800" letter-spacing=".5">${esc(v.t)}</text>`;
 for(let i=0;i<9;i++)o+=`<rect x="${x+74+i*((w-100)/9)}" y="${y+6}" width="${(w-100)/9-4}" height="14" rx="1" fill="#454b55"/>`;
 o+=`<circle cx="${x+w-12}" cy="${y+13}" r="4" fill="#19c98f"/></g>`;
 if(count>1)o=`<rect x="${x+6}" y="${y-6}" width="${w}" height="26" rx="3" fill="#2b2f36" opacity=".35"/><rect x="${x+3}" y="${y-3}" width="${w}" height="26" rx="3" fill="#2b2f36" opacity=".6"/>`+o+`<g><circle cx="${x+w+20}" cy="${y+13}" r="13" fill="#0a2540" stroke="#fff" stroke-width="2"/><text x="${x+w+20}" y="${y+18}" text-anchor="middle" fill="#fff" font-size="12" font-weight="700">×${count}</text></g>`;
 return o}
function disk(x,y,cache){return `<g><ellipse cx="${x+11}" cy="${y+12}" rx="11" ry="6" fill="${cache?'#e0a458':'#b8c4d0'}"/><ellipse cx="${x+11}" cy="${y+9}" rx="11" ry="6" fill="${cache?'#fde7c4':'#eef2f6'}" stroke="${cache?'#c47f1f':'#8a99a8'}"/><circle cx="${x+11}" cy="${y+9}" r="2" fill="#8a99a8"/></g>`}
const rows=h=>Math.max(1,arr(h.dg).length),cardH=h=>162+30*rows(h);
function hostCard(h,x,y,count,members){const w=300,bh=26+30*rows(h),ch=cardH(h),dgs=arr(h.dg);
 let o=`<g data-k="host"><title>${esc(count>1?count+' hosts, same configuration: '+members.join(', '):h.name)}\n${h.vendor.n} ${h.model}${h.serial?' · serial '+h.serial:''}\nESXi ${h.esxi} build ${h.build}\n${dgs.length?dgs.length+' disk groups':'Storage pool'}: ${h.diskText}${h.diskModels?' ('+h.diskModels+')':''}\n${h.vsan?'vSAN '+h.vsan:'no vSAN vmk'}</title>
 <rect x="${x}" y="${y}" width="${w+24}" height="${ch}" rx="10" fill="#fff" stroke="#9fb6cc"/>
 <text x="${x+12}" y="${y+22}" font-size="14" font-weight="700" fill="#0a2540">${esc(count>1?'Standard node ×'+count:h.name)}</text>${h.fd?`<text x="${x+w+12}" y="${y+22}" text-anchor="end" font-size="11.5" fill="#4b6178">FD ${esc(h.fd)}</text>`:''}`;
 o+=server(x+12,y+34,w-30,h.vendor,count);
 o+=`<text class="fit" data-w="${w}" x="${x+12}" y="${y+78}" font-size="11.5" fill="#0a2540"><tspan font-weight="700" fill="${h.vendor.c}">${esc(h.vendor.n)}</tspan> <tspan font-weight="700">${esc(h.model)}</tspan> · ESXi ${esc(h.esxi)}</text>`;
 o+=M.co?`<rect x="${x+12}" y="${y+88}" width="${w}" height="${bh}" rx="6" fill="#e4f3f4" stroke="#1f7f86" stroke-width="2" stroke-dasharray="7 5"/>`:`<rect x="${x+12}" y="${y+88}" width="${w}" height="${bh}" rx="6" fill="#f3f6fa" stroke="#d8e2ec"/>`;
 if(M.co)o+=`<text class="fit" data-w="${w-16}" x="${x+20}" y="${y+102}" font-size="11" font-weight="700" fill="#33506e">No local vSAN disk · compute only</text><text class="fit" data-w="${w-16}" x="${x+20}" y="${y+120}" font-size="11" fill="#4b6178">uses the remote vSAN datastore ${esc(M.ds)}</text>`;
 else if(dgs.length){o+=`<text class="fit" data-w="${w-16}" x="${x+20}" y="${y+102}" font-size="11" font-weight="700" fill="#33506e">${dgs.length} disk group${dgs.length>1?'s':''} · ${esc(h.diskText)} capacity · ${fmt(h.raw)} raw</text>`;
  dgs.forEach((g,gi)=>{const yy=y+110+gi*30,cap=arr(g.cap),sh=Math.min(cap.length,MAXD-1);o+=`<text x="${x+20}" y="${yy+14}" font-size="10.5" font-weight="700" fill="#4b6178">${esc(g.n)}</text><g><title>cache ${g.cache} TB ${esc(g.cm)}</title>${disk(x+52,yy,1)}</g><path d="M${x+80} ${yy+2} V${yy+20}" stroke="#c9d4df"/>`;
   for(let i=0;i<sh;i++)o+=disk(x+88+i*26,yy);if(cap.length>sh)o+=`<text x="${x+88+sh*26+2}" y="${yy+15}" font-size="12" font-weight="700" fill="#33506e">+${cap.length-sh}</text>`})}
 else{o+=`<text class="fit" data-w="${w-16}" x="${x+20}" y="${y+102}" font-size="11" font-weight="700" fill="#33506e">Storage pool · ${esc(h.diskText||'no disk listed')}${h.nvme?' NVMe':''} · ${fmt(h.raw)} raw</text>`;
  const show=Math.min(MAXD,h.disks);for(let i=0;i<show;i++)o+=disk(x+20+i*30,y+110);
  if(h.disks>show)o+=`<text x="${x+20+show*30+4}" y="${y+126}" font-size="13" font-weight="700" fill="#33506e">+${h.disks-show}</text>`}
 if(h.note)o+=`<text x="${x+w+4}" y="${y+88+bh-4}" text-anchor="end" font-size="10.5" font-weight="700" fill="#c0264f">⚠ ${esc(h.note)}</text>`;
 const vy=y+ch-36;o+=`<g data-k="vsan"><rect x="${x+12}" y="${vy}" width="${w}" height="26" rx="5" fill="#fff" stroke="#b8c7d6"/><rect x="${x+12}" y="${vy}" width="5" height="26" fill="${h.vsan?C.vsan:'#ff5c8a'}"/><text class="fit" data-w="${w-20}" x="${x+24}" y="${vy+17}" font-size="11.5" fill="#0a2540"><tspan font-weight="700" fill="#0f8a62">vSAN</tspan> ${esc(h.vsan||'no vSAN VMkernel adapter')}</text></g></g>`;
 return o}
const short=n=>/^\d+\.\d+\.\d+\.\d+$/.test(n)?n:String(n).split('.')[0];
function sw(x,y,w,name){return `<g><title>${esc(name)} (CDP / LLDP)</title><rect x="${x}" y="${y}" width="${w}" height="24" rx="4" fill="#d2561f" stroke="#8a3412"/><circle cx="${x+w-10}" cy="${y+12}" r="3" fill="#19c98f"/><text class="fit" data-w="${w-26}" x="${x+8}" y="${y+16.5}" font-size="12.5" font-weight="700" fill="#fff">${esc(short(name))}</text></g>`}
function slotDraw(x,y,s){const c=C[s.k]||C.mgmt;let o=`<g data-k="${s.k}"><title>${esc(arr(s.vmks).join(', '))}: ${esc(arr(s.svc).join(', '))}\nuplinks ${esc(arr(s.nics).join(', '))}</title>`;const tot=s.n+s.sb;
 for(let i=0;i<tot;i++){const ax=x+i*14,sb=i>=s.n;o+=`<path d="M${ax} ${y} V${y+70}" stroke="${c}" stroke-width="5"${sb?' stroke-dasharray="8 5"':''}/><path d="M${ax-7} ${y+8} L${ax} ${y-2} L${ax+7} ${y+8}Z M${ax-7} ${y+62} L${ax} ${y+72} L${ax+7} ${y+62}Z" fill="${c}"/>`}
 const tx=x+tot*14+6;o+=`<text x="${tx}" y="${y+26}" font-size="13" font-weight="700" fill="#0a2540">${s.n} × ${spd(s.spd)}${s.sb?` <tspan font-weight="400" font-size="11">+ ${s.sb} standby</tspan>`:''}</text><text class="fit" data-w="${200-tot*14}" x="${tx}" y="${y+42}" font-size="11.5" fill="#33506e">${esc(arr(s.svc).join(' · '))}</text><text x="${tx}" y="${y+57}" font-size="10.5" fill="#6f8aa6">${esc(arr(s.vmks).join(', '))}</text></g>`;
 const sws=arr(s.sw),ys=y+92;
 if(!sws.length)o+=`<rect x="${x-8}" y="${ys}" width="206" height="24" rx="4" fill="none" stroke="${c}" stroke-dasharray="5 4"/><text x="${x}" y="${ys+16}" font-size="11.5" fill="#33506e">${M.mode==='2-node'&&s.k==='vsan'?'direct connect? no switch seen':'switch not seen (no CDP / LLDP)'}</text>`;
 else{const k=Math.min(3,sws.length);for(let i=0;i<k;i++)o+=sw(x-8,ys+i*30,206,sws[i]);if(sws.length>k)o+=`<text x="${x-8}" y="${ys+k*30+12}" font-size="11.5" fill="#33506e"><title>${esc(sws.slice(k).join(', '))}</title>+ ${sws.length-k} more switch${sws.length-k>1?'es':''}</text>`}
 return o}
function draw(){
 const zones=arr(M.zones).filter(z=>st.s==='all'||z.n===st.s),o=[];
 const Z=zones.map(z=>{const hs=arr(z.hosts).map(n=>HB[n]);let list;
  if(st.h==='std'&&!st.n&&M.mode!=='2-node'){const g={};hs.forEach(h=>{(g[h.sig]=g[h.sig]||[]).push(h)});list=Object.values(g).map(a=>({h:a[0],count:a.length,members:a.map(m=>m.name)}))}
  else list=(st.n?hs.slice(0,st.n):hs).map(h=>({h,count:1,members:[h.name]}));
  const zw=Math.max(700,arr(z.slots).length*230+20),cols=Math.max(2,Math.floor((zw-18)/340)),ch=Math.max(...hs.map(cardH))+16,nr=Math.ceil(list.length/cols);
  return{z,hs,list,zw,cols,ch,zh:50+nr*ch-10}});
 const W=Math.max(780,Z.reduce((a,q)=>a+q.zw,0)+60*(Z.length-1)+40),top=M.witness?210:30,cx=W/2;let x=(W-(Z.reduce((a,q)=>a+q.zw,0)+60*(Z.length-1)))/2,maxY=top;
 const zhMax=Math.max(...Z.map(q=>q.zh));
 if(M.witness){const w=M.witness;o.push(`<text x="${cx}" y="34" text-anchor="middle" font-size="20" font-weight="300" fill="#0a2540">Witness${w.fd&&!/witness/i.test(w.fd)?' · '+esc(w.fd):''}</text>`);
  o.push(`<g data-k="wit"><title>${esc(w.name)}\n${esc(w.vendor.n)} ${esc(w.model)} · ESXi ${esc(w.esxi)}</title><rect x="${cx-180}" y="48" width="360" height="104" rx="10" fill="#f6f0fd" stroke="${C.wit}" stroke-width="2"/>${server(cx-160,62,260,w.vendor,1)}<text class="fit" data-w="330" x="${cx-160}" y="110" font-size="12" font-weight="700" fill="#0a2540">${esc(w.name)} · ${w.appliance?'witness appliance':esc(w.vendor.n+' '+w.model)}</text><text class="fit" data-w="330" x="${cx-160}" y="127" font-size="11.5" fill="#4b6178">${esc([w.l1,'ESXi '+w.esxi].filter(Boolean).join(' · '))}</text></g>`)}
 Z.forEach((q,si)=>{const x0=x,z=q.z,alt=M.mode==='Stretched'&&z.r==='secondary site';
  o.push(`<rect x="${x0}" y="${top}" width="${q.zw}" height="${zhMax}" rx="16" fill="${alt?'#f1e8fb':'#e6f0fb'}" stroke="${alt?'#8a4fd0':'#3b78c4'}" stroke-dasharray="6 4"/><text x="${x0+18}" y="${top+30}" font-size="20" font-weight="300" fill="#0a2540">${esc(z.title)} · ${esc(z.r)}</text><text x="${x0+q.zw-18}" y="${top+30}" text-anchor="end" font-size="12.5" fill="#33506e">${q.hs.length} host${q.hs.length>1?'s':''}${z.fd?' · fault domain '+esc(z.fd):''}${M.co?'':' · '+fmt(q.hs.reduce((a,h)=>a+h.raw,0))+' raw'}</text>`);
  q.list.forEach((e,i)=>o.push(hostCard(e.h,x0+18+(i%q.cols)*340,top+50+Math.floor(i/q.cols)*q.ch,e.count,e.members)));
  const sy=top+zhMax+22;arr(z.slots).forEach((s,i)=>o.push(slotDraw(x0+40+i*230,sy,s)));
  const swRows=Math.max(1,...arr(z.slots).map(s=>Math.min(3,arr(s.sw).length)+(arr(s.sw).length>3?1:0)));maxY=Math.max(maxY,sy+92+(arr(z.slots).length?swRows*30:0));
  if(M.witness)o.push(`<g data-k="wit"><path d="M${cx+(x0+q.zw/2<cx?-120:x0+q.zw/2>cx?120:0)} 152 L${x0+q.zw/2} ${top}" stroke="${C.wit}" stroke-width="4" fill="none" stroke-dasharray="10 6"/></g>`);
  x+=q.zw+60});
 if(M.witness)o.push(`<text x="${cx+192}" y="104" font-size="12" font-weight="600" fill="${C.wit}">${esc(M.witness.link)}</text>`);
 if(M.mode==='Stretched'&&Z.length===2){const xi=Z[0].zw+(W-(Z[0].zw+Z[1].zw+60))/2,yi=top+zhMax/2;o.push(`<g data-k="vsan"><path d="M${xi+4} ${yi} H${xi+56}" stroke="#7c3aed" stroke-width="5"/><path d="M${xi+14} ${yi-8} L${xi+2} ${yi} L${xi+14} ${yi+8}Z M${xi+46} ${yi-8} L${xi+58} ${yi} L${xi+46} ${yi+8}Z" fill="#7c3aed"/><text x="${xi+30}" y="${yi-14}" text-anchor="middle" font-size="11" font-weight="600" fill="#7c3aed">inter-site</text></g>`)}
 // datastore banner
 const v=arr(M.views).find(q=>q.k===st.p)||arr(M.views)[0],hasWi=v.use&&v.wt!=null;
 const usable=hasWi?v.wt:Math.max(0,(M.raw-M.reserve)*v.f),by=maxY+30,bw=W-40,wide=bw>=1300,c2=wide?bw*0.48:70,c3=wide?bw*0.72:380,dy=wide?0:220,bh=wide?240:400;
 let b=`<g data-k="cap">${M.co?`<rect x="20" y="${by}" width="${bw}" height="${bh}" rx="40" fill="#1f7f86"/><rect x="28" y="${by+8}" width="${bw-16}" height="${bh-16}" rx="34" fill="none" stroke="#fff" stroke-width="4" stroke-dasharray="16 10"/><rect x="64" y="${by-15}" width="230" height="30" rx="15" fill="#fff" stroke="#1f7f86" stroke-width="3"/><text x="179" y="${by+5}" text-anchor="middle" font-size="13" font-weight="800" fill="#1f7f86" letter-spacing=".5">REMOTE DATASTORE</text>`:`<rect x="20" y="${by}" width="${bw}" height="${bh}" rx="40" fill="#4a90d0"/>`}<text x="70" y="${by+44}" font-size="24" font-weight="600" fill="#fff">${M.co?'Remote vSAN datastore':'vSAN datastore'}${M.ds?' · '+esc(M.ds):''}</text>`;
 if(M.co){const ol=M.owner?(M.ownerFile?`<a href="${esc(M.ownerFile)}.html"><tspan text-decoration="underline">${esc(M.owner)}</tspan></a>`:esc(M.owner)):'another vCenter (not collected)';
  b+=`<text x="70" y="${by+74}" font-size="16" fill="#fff">Served by cluster ${ol}${M.arch?' · '+esc(M.arch):''}${M.ownerMode?' · '+esc(M.ownerMode.toLowerCase()):''}</text><text x="70" y="${by+100}" font-size="16" fill="#fff">This cluster: compute only (vSAN client) · ${arr(M.hosts).length} hosts</text><text x="70" y="${by+126}" font-size="16" font-weight="700" fill="#fff">No local vSAN disk: capacity and policies are the server cluster ones</text>`}
 else{b+=`<text x="70" y="${by+74}" font-size="16" fill="#fff">Type: ${esc(M.arch)} · ${esc(M.mode.toLowerCase())} · ${arr(M.hosts).length} hosts${M.witness?' + witness':''}</text><text x="70" y="${by+100}" font-size="16" fill="#fff">Raw: ${fmt(M.raw)} · reserve ${fmt(M.reserve)} (estimate)</text>`;
 if(v.f||hasWi){b+=`<text x="70" y="${by+126}" font-size="16" font-weight="700" fill="#fff">Usable, ${esc(v.l)}${v.use?' (in use, '+v.vms+' VMs)':''}: ${fmt(usable)}${hasWi?'':' (estimate)'}</text>`;
  if(hasWi&&v.wf!=null)b+=`<text x="70" y="${by+146}" font-size="13" fill="#fff">vCenter what-if for this policy: ${fmt(v.wf)} free</text>`}
 else b+=`<text x="70" y="${by+126}" font-size="16" font-weight="700" fill="#ffe0e8">${esc(v.l)}: ${esc(v.why)}</text>`}
 if(M.total){const used=M.total-M.free,r=Math.min(1,used/M.total),bx=70,bwid=Math.min(560,(wide?bw*0.45:bw)-70),yb=by+(hasWi&&v.wf!=null?176:156);
  b+=`<text x="${bx}" y="${yb-6}" font-size="13" font-weight="700" fill="#fff">Usage (vCenter) · total ${fmt(M.total)}${M.ratio?' · efficiency '+esc(M.ratio)+'×':''}</text>`;
  b+=`<rect x="${bx}" y="${yb}" width="${bwid}" height="24" rx="5" fill="#ffffff40" stroke="#fff"/><rect x="${bx}" y="${yb}" width="${bwid*r}" height="24" rx="5" fill="${M.errAt&&used>=M.errAt?'#ff5c8a':M.warnAt&&used>=M.warnAt?'#ffd166':'#fff'}"/>`;
  b+=`<text x="${bx+6}" y="${yb+16.5}" font-size="12.5" font-weight="700" fill="#0a2540">used ${fmt(used)} (${Math.round(r*100)} %)</text><text x="${bx+bwid-6}" y="${yb+16.5}" text-anchor="end" font-size="12.5" font-weight="700" fill="#0a2540">free ${fmt(M.free)}</text>`;
  [[M.warnAt,'#ffd166','warning'],[M.errAt,'#ff5c8a','error']].forEach(([t,c,l],i)=>{if(!t||t>M.total)return;const tx=bx+bwid*t/M.total;b+=`<g><title>vSAN ${l} threshold${M.customThr?' (custom)':''}: ${fmt(t)}</title><path d="M${tx} ${yb-6} V${yb+1} M${tx} ${yb+23} V${yb+30}" stroke="${c}" stroke-width="3"/>${(()=>{const lt=l+' '+fmt(t),lw=lt.length*6.6+12,lx=i?tx-2:tx-lw+2;return `<rect x="${lx}" y="${yb+30}" width="${lw}" height="17" rx="8" fill="${c}"/><text x="${lx+lw/2}" y="${yb+42.5}" text-anchor="middle" font-size="11" font-weight="700" fill="#0a2540">${lt}</text>`})()}</g>`})}
 b+=`<text x="${c2}" y="${by+dy+44}" font-size="16" font-weight="700" fill="#fff" text-decoration="underline">Features</text>${arr(M.feat).map((p,i)=>`<text x="${c2}" y="${by+dy+70+i*20}" font-size="14" fill="#fff" opacity="${p[1]?1:.55}">${p[1]?'✔':'✖'} ${esc(p[0])}</text>`).join('')}`;
 const pol=arr(M.views).filter(q=>q.use),cl=arr(M.clients),np=cl.length?3:6;b+=`<text x="${c3}" y="${by+dy+44}" font-size="16" font-weight="700" fill="#fff" text-decoration="underline">Policies in use</text>${M.co?`<text x="${c3}" y="${by+dy+70}" font-size="14" fill="#fff" opacity=".8">see the server cluster</text>`:pol.length?pol.slice(0,np).map((q,i)=>`<text class="fit" data-w="${bw-c3-30}" x="${c3}" y="${by+dy+70+i*20}" font-size="14" fill="#fff">${esc(q.l)} · ${esc(q.prot)} · ${q.vms} VMs</text>`).join(''):`<text x="${c3}" y="${by+dy+70}" font-size="14" fill="#fff" opacity=".7">not collected</text>`}`;
 if(cl.length){const cy=by+dy+70+Math.max(1,Math.min(pol.length,np))*20+12;b+=`<text x="${c3}" y="${cy}" font-size="16" font-weight="700" fill="#fff" text-decoration="underline">Also mounted by (compute only)</text>`+cl.slice(0,4).map((q,i)=>`<text x="${c3}" y="${cy+26+i*20}" font-size="14" fill="#fff">${q.f?`<a href="${esc(q.f)}.html"><tspan text-decoration="underline">${esc(q.id)}</tspan></a>`:esc(q.id)}${q.h?' · '+q.h+' hosts':''}</text>`).join('')}
 b+=`</g>`;
 o.push(b);
 o.push(`<a href="mailto:valentin@vcollin.com"><text x="${W-16}" y="${by+bh+26}" text-anchor="end" font-size="12.5" font-weight="600" fill="#6f8aa6">Made by valentin@vcollin.com · © ${YEAR} Valentin Collin</text></a>`);
 svg.innerHTML=o.join('');svg.querySelectorAll('[data-k]').forEach(el=>{el.style.opacity=!st.t||['host','cap'].includes(el.dataset.k)||el.dataset.k===st.t?1:.12});
 svg.querySelectorAll('text.fit').forEach(t=>{const m=+t.dataset.w;if(m>0&&t.getComputedTextLength()>m){t.setAttribute('textLength',m);t.setAttribute('lengthAdjust','spacingAndGlyphs')}});
 pz.load(W,by+bh+40);controls()}
function controls(){const b=(k,v,l)=>`<button data-${k}="${esc(v)}" aria-pressed="${st[k]===v}">${esc(l)}</button>`;
 const zs=arr(M.zones);
 document.getElementById('hp').innerHTML=`<span class="seg"><b>Hosts</b>${M.mode!=='2-node'?b('h','std','Standard nodes'):''}${b('h','all','Every host')}<label>&nbsp;first <input id="hn" type="number" min="1" placeholder="all" value="${st.n||''}"> per site</label></span>`+
  (zs.length>1?`<span class="seg"><b>${M.mode==='Stretched'?'Site':'Fault domain'}</b>${b('s','all','All')}${zs.map(z=>b('s',z.n,z.n)).join('')}</span>`:'')+
  (M.co?'':`<span class="seg"><b>Capacity view</b>${arr(M.views).map(q=>b('p',q.k,q.l+(q.use?' (in use)':''))).join('')}</span>`)+`<span class="seg"><b>Unit</b>${b('u','TB','TB')}${b('u','TiB','TiB')}</span><span class="seg"><b>Traffic</b>${b('t','vsan','vSAN')}${M.witness?b('t','wit','Witness'):''}${b('t','mgmt','Other')}</span>`}
document.getElementById('ttl').textContent='vSAN LLD - '+M.id;
document.getElementById('sub').textContent=`${M.co?'vSAN client of '+M.ds+(M.owner?' (cluster '+M.owner+')':''):'vSAN '+M.arch} · ${M.mode} · ${arr(M.hosts).length} hosts${M.witness?' + witness':''}${M.dc?' · datacenter '+M.dc:''} · vCenter ${M.vc} ${M.vcv||''} · ESXi ${M.esxi}${M.health?' · vSAN health '+M.health:''}`;
{const nav=arr(NAV),cur=nav.find(n=>n.f===M.file)||{},doms=[];nav.forEach(n=>{if(n.g&&!doms.find(d=>d.g===n.g))doms.push({g:n.g,t:n.t,u:n.u,c:nav.filter(q=>q.g===n.g).length})});
 const idx=nav.find(n=>n.idx);
 if(idx||doms.length)document.getElementById('dtabs').innerHTML=(idx?`<a href="${esc(idx.u)}">Index</a>`:'')+doms.map(d=>`<a href="${esc(d.u)}"${d.g===cur.g?' aria-current="page"':''}>${esc(d.g)}<small>${esc([d.t,d.c+' cluster'+(d.c>1?'s':'')].filter(Boolean).join(' · '))}</small></a>`).join('');
 document.getElementById('tabs').innerHTML=nav.filter(n=>!n.idx&&(!doms.length||n.g===cur.g)).map(n=>`<a href="${esc(n.u||n.f+'.html')}"${n.f===M.file?' aria-current="page"':''}>${esc(n.id)}<small>${esc([n.a,n.m,n.h+' hosts',n.v].filter(Boolean).join(' · '))}</small></a>`).join('')}
document.getElementById('finds').innerHTML=arr(M.finds).map(f=>`<div class="f ${f.l}"><b>${esc(f.t)}</b>${esc(f.x)}</div>`).join('')||'<p>No check.</p>';
document.getElementById('tb').innerHTML=arr(M.hosts).map(h=>`<tr><td>${esc(h.name)}</td><td>${esc(h.zone)}${h.fd&&h.fd!==h.zone?' / '+esc(h.fd):''}</td><td>${esc(h.vendor.n)}</td><td>${esc(h.model)}</td><td>${esc(h.serial)}</td><td>${esc(h.esxi)} ${esc(h.build)}</td><td>${arr(h.dg).length?arr(h.dg).map(g=>esc(g.n)+': cache '+g.cache+' TB + '+arr(g.cap).length+' × '+(arr(g.cap)[0]||0)+' TB').join('<br>'):esc(h.diskText)}${h.diskModels?'<br><small>'+esc(h.diskModels)+'</small>':''}</td><td>${h.raw} TB</td><td>${esc(h.vsan)}</td></tr>`).join('');
document.getElementById('nt').innerHTML=arr(M.hosts).concat(M.witness?[]:[]).map(h=>arr(h.vmks).map(v=>`<tr><td>${esc(h.name)}</td><td>${esc(v.vmk)}</td><td>${esc(arr(v.svc).join(', '))}</td><td>${esc(v.ip)}</td><td>${esc(v.mtu)}</td><td>${esc(v.sw)} / ${esc(v.pg)}</td><td>${esc(arr(v.act).join(', '))} (${spd(v.spd)})</td><td>${esc(arr(v.sby).join(', '))}</td><td>${esc(Object.entries(v.nb||{}).map(e=>e[0]+': '+e[1]).join(' · '))}</td></tr>`).join('')).join('');
document.getElementById('hp').addEventListener('click',e=>{const t=e.target.closest('button');if(!t)return;const [k,v]=Object.entries(t.dataset)[0];if(k==='h'){st.h=v;st.n=0}else if(k==='t')st.t=st.t===v?null:v;else st[k]=v;draw()});
document.getElementById('hp').addEventListener('change',e=>{if(e.target.id!=='hn')return;st.n=parseInt(e.target.value,10)||0;st.h='all';draw()});
function PZ(svg,stage){
 const zp=stage.querySelector('.zp');let W=1,H=1,v={x:0,y:0,w:1,h:1},drag=null,moved=false;
 const cw=()=>stage.clientWidth||1,ch=()=>stage.clientHeight||1;
 const set=()=>{svg.setAttribute('viewBox',`${v.x} ${v.y} ${v.w} ${v.h}`);zp.textContent=Math.round(cw()/v.w*100)+'%'};
 const size=()=>{const nat=H*Math.min(1,cw()/W)+2;stage.style.height=Math.round(Math.max(380,Math.min(nat,innerHeight*.82)))+'px'};
 const fit=()=>{const s=Math.min(cw()/W,ch()/H,1);v.w=cw()/s;v.h=ch()/s;v.x=(W-v.w)/2;v.y=(H-v.h)/2;set()};
 const fitW=()=>{const s=Math.min(cw()/W,1);v.w=cw()/s;v.h=ch()/s;v.x=(W-v.w)/2;v.y=H>v.h?0:(H-v.h)/2;set()};
 const zoom=(f,px=cw()/2,py=ch()/2)=>{const s=cw()/v.w,ns=Math.max(.05,Math.min(8,s*f));f=ns/s;const sx=v.x+px*v.w/cw(),sy=v.y+py*v.h/ch();v.w/=f;v.h/=f;v.x=sx-px*v.w/cw();v.y=sy-py*v.h/ch();set()};
 const pos=e=>{const r=stage.getBoundingClientRect();return[e.clientX-r.left,e.clientY-r.top]};
 stage.tabIndex=0;
 stage.addEventListener('wheel',e=>{e.preventDefault();const d=e.deltaY*(e.deltaMode===1?40:e.deltaMode===2?800:1);zoom(Math.exp(-d*.0015),...pos(e))},{passive:false});
 stage.addEventListener('pointerdown',e=>{moved=false;if(e.button!==0||e.target.closest('.zoom'))return;drag={x:e.clientX,y:e.clientY,id:e.pointerId}});
 stage.addEventListener('pointermove',e=>{if(!drag)return;const dx=e.clientX-drag.x,dy=e.clientY-drag.y;if(!moved&&Math.hypot(dx,dy)<4)return;
  if(!moved){moved=true;stage.setPointerCapture(drag.id);stage.classList.add('drag')}
  v.x-=dx*v.w/cw();v.y-=dy*v.h/ch();drag.x=e.clientX;drag.y=e.clientY;set()});
 const end=()=>{drag=null;stage.classList.remove('drag')};
 stage.addEventListener('pointerup',end);stage.addEventListener('pointercancel',end);
 stage.addEventListener('click',e=>{if(moved){e.preventDefault();e.stopPropagation();moved=false}},true);
 stage.addEventListener('dblclick',e=>{if(e.target.closest('.zoom'))return;e.preventDefault();zoom(e.shiftKey?1/1.8:1.8,...pos(e))});
 stage.querySelector('.zoom').addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;const z=b.dataset.z;
  if(z==='in')zoom(1.4);else if(z==='out')zoom(1/1.4);else if(z==='fit')fit();else if(z==='width')fitW();else{const cx=v.x+v.w/2,cy=v.y+v.h/2;v.w=cw();v.h=ch();v.x=cx-v.w/2;v.y=cy-v.h/2;set()}});
 stage.addEventListener('keydown',e=>{if(e.key==='+'||e.key==='=')zoom(1.25);else if(e.key==='-')zoom(.8);else if(e.key==='0')fit();else return;e.preventDefault()});
 let rt;addEventListener('resize',()=>{clearTimeout(rt);rt=setTimeout(()=>{size();fitW()},150)});
 return{load(w,h){W=w;H=h;size();fitW()}};
}
draw();
}
</script></body></html>
'@

#endregion

#region --- Output ---

$nav = @($models | Sort-Object { $_.id } | ForEach-Object { [ordered]@{ id = $_.id; f = $_.file; a = $_.arch; m = $_.mode; h = @($_.hosts).Count; v = (@($_.hosts | ForEach-Object { $_.vendor.n } | Sort-Object -Unique) -join ', ') } })
$navJson = (ConvertTo-Json -InputObject @($nav) -Depth 5 -Compress) -replace '</', '<\/'
$year = (Get-Date).Year
$written = [System.Collections.Generic.List[string]]::new()

foreach ($m in $models) {
    $base = Join-Path $OutputFolder $m.file
    Write-Log "$($m.id): vSAN $($m.arch), $($m.mode), $(@($m.hosts).Count) host(s), $(@($m.finds | Where-Object { $_.l -eq 'warn' }).Count) warning(s)"

    #region --- HTML ---
    if ($Format -contains 'Html') {
        $json = (ConvertTo-Json -InputObject $m -Depth 15 -Compress) -replace '</', '<\/'
        $page = $HtmlTemplate.Replace('__MODEL__', $json).Replace('__NAV__', $navJson).Replace('__YEAR__', "$year").Replace('__MAXD__', "$MaxDisksShown").
            Replace('__TITLE__', (ConvertTo-XmlText "vSAN LLD - $($m.id)")).Replace('__FOOTER__', "New-VsanLldDiagram $ScriptVersion · $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
        Write-Utf8File "$base.html" $page
        $written.Add("$base.html")
    }
    #endregion

    #region --- draw.io (default view: standard nodes, every site, policy in use, TB) ---
    if ($Format -contains 'DrawIo') {
        $cells = [System.Text.StringBuilder]::new()
        $script:cellId = 1
        $addCell = {
            param([string]$Value, [string]$Style, [double]$X, [double]$Y, [double]$W, [double]$H, [string]$Tip)
            $script:cellId++
            $tipAttr = if ($Tip) { " tooltip=`"$(ConvertTo-XmlText $Tip)`"" } else { "" }
            [void]$cells.Append("<object id=`"c$($script:cellId)`" label=`"$(ConvertTo-XmlText $Value)`"$tipAttr><mxCell style=`"$Style`" vertex=`"1`" parent=`"1`"><mxGeometry x=`"$([math]::Round($X,1))`" y=`"$([math]::Round($Y,1))`" width=`"$([math]::Round($W,1))`" height=`"$([math]::Round($H,1))`" as=`"geometry`"/></mxCell></object>")
        }
        $addEdge = {
            param([double]$X1, [double]$Y1, [double]$X2, [double]$Y2, [string]$Style)
            $script:cellId++
            [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" style=`"$Style`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$([math]::Round($X1,1))`" y=`"$([math]::Round($Y1,1))`" as=`"sourcePoint`"/><mxPoint x=`"$([math]::Round($X2,1))`" y=`"$([math]::Round($Y2,1))`" as=`"targetPoint`"/></mxGeometry></mxCell>")
        }
        $txt = { param([string]$Html, [double]$X, [double]$Y, [double]$W, [double]$H, [string]$Extra) & $addCell $Html "text;html=1;fillColor=none;strokeColor=none;whiteSpace=wrap;align=left;verticalAlign=top;spacing=0;fontColor=#0a2540;$Extra" $X $Y $W $H }
        $tb = { param([double]$Tb) if ($Tb -ge 1000) { "$([math]::Round($Tb / 1000, 2)) PB" } elseif ($Tb -ge 100) { "$([math]::Round($Tb)) TB" } else { "$([math]::Round($Tb, 1)) TB" } }
        $serverCells = {
            param([double]$X, [double]$Y, [double]$W, $Vendor, [int]$Count)
            if ($Count -gt 1) {
                & $addCell "" "rounded=1;arcSize=10;fillColor=#2b2f36;strokeColor=none;opacity=35;" ($X + 6) ($Y - 6) $W 26
                & $addCell "" "rounded=1;arcSize=10;fillColor=#2b2f36;strokeColor=none;opacity=60;" ($X + 3) ($Y - 3) $W 26
            }
            & $addCell "" "rounded=1;arcSize=10;fillColor=#2b2f36;strokeColor=#111111;" $X $Y $W 26
            for ($i = 0; $i -lt 9; $i++) { & $addCell "" "fillColor=#454b55;strokeColor=none;" ($X + 74 + $i * (($W - 100) / 9)) ($Y + 6) ((($W - 100) / 9) - 4) 14 }
            & $addCell "" "ellipse;fillColor=#19c98f;strokeColor=none;" ($X + $W - 16) ($Y + 9) 8 8
            & $addCell "<b>$(ConvertTo-XmlText $Vendor.t)</b>" "rounded=1;arcSize=10;html=1;fillColor=$($Vendor.c);strokeColor=none;fontColor=#ffffff;fontSize=11;" $X $Y 66 26
            if ($Count -gt 1) { & $addCell "<b>×$Count</b>" "ellipse;html=1;fillColor=#0a2540;strokeColor=#ffffff;strokeWidth=2;fontColor=#ffffff;fontSize=12;" ($X + $W + 7) ($Y) 26 26 }
        }
        $diskCell = { param([double]$X, [double]$Y, [bool]$Cache) & $addCell "" "shape=cylinder3;boundedLbl=1;size=4;fillColor=$(if ($Cache) { '#fde7c4' } else { '#eef2f6' });strokeColor=$(if ($Cache) { '#c47f1f' } else { '#8a99a8' });" $X $Y 22 16 }
        $colors = @{ vsan = '#19c98f'; wit = '#8a4fd0'; mgmt = '#3b78c4' }

        $hostByName = @{}; foreach ($h4 in $m.hosts) { $hostByName[$h4.name] = $h4 }
        $zl = foreach ($z in $m.zones) {
            $hs = @($z.hosts | ForEach-Object { $hostByName[$_] })
            $list = @(if ($m.mode -eq '2-node') { $hs | ForEach-Object { @{ h = $_; count = 1; members = @($_.name) } } }
                    else { $hs | Group-Object { $_.sig } | ForEach-Object { @{ h = $_.Group[0]; count = $_.Count; members = @($_.Group | ForEach-Object { $_.name }) } } })
            $zw = [math]::Max(700, @($z.slots).Count * 230 + 20)
            $cols = [math]::Max(2, [math]::Floor(($zw - 18) / 340))
            $chMax = (@($hs | ForEach-Object { 162 + 30 * [math]::Max(1, @($_.dg).Count) }) | Measure-Object -Maximum).Maximum + 16
            @{ z = $z; hs = $hs; list = $list; zw = $zw; cols = $cols; ch = $chMax; zh = 50 + [math]::Ceiling($list.Count / $cols) * $chMax - 10 }
        }
        $zl = @($zl)
        $sumW = ($zl | ForEach-Object { $_.zw } | Measure-Object -Sum).Sum + 60 * ($zl.Count - 1)
        $diagW = [math]::Max(780, $sumW + 40); $top = if ($m.witness) { 210 } else { 30 }; $cxw = $diagW / 2
        $zhMax = ($zl | ForEach-Object { $_.zh } | Measure-Object -Maximum).Maximum
        $zx = ($diagW - $sumW) / 2; $maxY = $top

        if ($m.witness) {
            $w = $m.witness
            & $txt "<font style='font-size:20px'>Witness$(if ($w.fd -and $w.fd -notmatch '(?i)witness') { ' · ' + (ConvertTo-XmlText $w.fd) })</font>" ($cxw - 200) 14 400 30 "align=center;"
            & $addCell "" "rounded=1;arcSize=8;fillColor=#f6f0fd;strokeColor=#8a4fd0;strokeWidth=2;" ($cxw - 180) 48 360 104 "$($w.name) $($w.vendor.n) $($w.model)"
            & $serverCells ($cxw - 160) 62 260 $w.vendor 1
            & $txt "<b>$(ConvertTo-XmlText $w.name) · $(if ($w.appliance) { 'witness appliance' } else { ConvertTo-XmlText "$($w.vendor.n) $($w.model)" })</b><br><font color='#4b6178'>$(ConvertTo-XmlText ((@($w.l1, "ESXi $($w.esxi)") | Where-Object { $_ }) -join ' · '))</font>" ($cxw - 160) 98 340 40 "fontSize=11.5;"
            & $txt "<b>$(ConvertTo-XmlText $w.link)</b>" ($cxw + 192) 92 300 20 "fontColor=#8a4fd0;fontSize=12;"
        }
        foreach ($q in $zl) {
            $x0 = $zx; $z = $q.z
            $alt = $m.mode -eq 'Stretched' -and $z.r -eq 'secondary site'
            & $addCell "" "rounded=1;arcSize=4;dashed=1;fillColor=$(if ($alt) { '#f1e8fb' } else { '#e6f0fb' });strokeColor=$(if ($alt) { '#8a4fd0' } else { '#3b78c4' });" $x0 $top $q.zw $zhMax
            & $txt "<font style='font-size:20px'>$(ConvertTo-XmlText $z.title) · $(ConvertTo-XmlText $z.r)</font>" ($x0 + 18) ($top + 8) 420 30
            $zRaw = ($q.hs | ForEach-Object { $_.raw } | Measure-Object -Sum).Sum
            & $txt "$($q.hs.Count) host(s)$(if ($z.fd) { ' · fault domain ' + (ConvertTo-XmlText $z.fd) })$(if (-not $m.co) { " · $(& $tb $zRaw) raw" })" ($x0 + $q.zw - 318) ($top + 16) 300 20 "align=right;fontSize=12.5;fontColor=#33506e;"
            $i = 0
            foreach ($e in $q.list) {
                $hx = $x0 + 18 + ($i % $q.cols) * 340; $hy = $top + 50 + [math]::Floor($i / $q.cols) * $q.ch; $i++
                $hh = $e.h; $rowsN = [math]::Max(1, @($hh.dg).Count); $ch = 162 + 30 * $rowsN; $bh = 26 + 30 * $rowsN
                & $addCell "" "rounded=1;arcSize=4;fillColor=#ffffff;strokeColor=#9fb6cc;" $hx $hy 324 $ch "$($e.members -join ', ')`n$($hh.vendor.n) $($hh.model) · ESXi $($hh.esxi) build $($hh.build)`n$($hh.diskText) $($hh.diskModels)`n$($hh.vsan)"
                & $txt "<b>$(ConvertTo-XmlText $(if ($e.count -gt 1) { "Standard node ×$($e.count)" } else { $hh.name }))</b>" ($hx + 12) ($hy + 8) 220 20 "fontSize=14;"
                if ($hh.fd) { & $txt "FD $(ConvertTo-XmlText $hh.fd)" ($hx + 160) ($hy + 10) 152 18 "align=right;fontSize=11.5;fontColor=#4b6178;" }
                & $serverCells ($hx + 12) ($hy + 34) 270 $hh.vendor $e.count
                & $txt "<b><font color='$($hh.vendor.c)'>$(ConvertTo-XmlText $hh.vendor.n)</font> $(ConvertTo-XmlText $hh.model)</b> · ESXi $(ConvertTo-XmlText $hh.esxi)" ($hx + 12) ($hy + 66) 300 18 "fontSize=11;"
                & $addCell "" $(if ($m.co) { "rounded=1;arcSize=6;fillColor=#e4f3f4;strokeColor=#1f7f86;strokeWidth=2;dashed=1;" } else { "rounded=1;arcSize=6;fillColor=#f3f6fa;strokeColor=#d8e2ec;" }) ($hx + 12) ($hy + 88) 300 $bh
                if ($m.co) {
                    & $txt "<b>No local vSAN disk · compute only</b><br>uses the remote vSAN datastore $(ConvertTo-XmlText $m.ds)" ($hx + 20) ($hy + 91) 290 32 "fontSize=10.5;fontColor=#33506e;"
                } elseif (@($hh.dg).Count) {
                    & $txt "<b>$(@($hh.dg).Count) disk group(s) · $(ConvertTo-XmlText $hh.diskText) capacity · $(& $tb $hh.raw) raw</b>" ($hx + 20) ($hy + 91) 290 16 "fontSize=10.5;fontColor=#33506e;"
                    $gi = 0
                    foreach ($g in $hh.dg) {
                        $yy = $hy + 110 + $gi * 30; $gi++
                        & $txt "<b>$(ConvertTo-XmlText $g.n)</b>" ($hx + 20) ($yy + 3) 30 14 "fontSize=10.5;fontColor=#4b6178;"
                        & $diskCell ($hx + 52) $yy $true
                        $capN = @($g.cap).Count; $shown = [math]::Min($capN, $MaxDisksShown - 1)
                        for ($k = 0; $k -lt $shown; $k++) { & $diskCell ($hx + 88 + $k * 26) $yy $false }
                        if ($capN -gt $shown) { & $txt "<b>+$($capN - $shown)</b>" ($hx + 90 + $shown * 26) ($yy + 2) 40 16 "fontSize=12;fontColor=#33506e;" }
                    }
                } else {
                    & $txt "<b>Storage pool · $(ConvertTo-XmlText $hh.diskText)$(if ($hh.nvme) { ' NVMe' }) · $(& $tb $hh.raw) raw</b>" ($hx + 20) ($hy + 91) 290 16 "fontSize=10.5;fontColor=#33506e;"
                    $shown = [math]::Min([int]$hh.disks, $MaxDisksShown)
                    for ($k = 0; $k -lt $shown; $k++) { & $diskCell ($hx + 20 + $k * 30) ($hy + 112) $false }
                    if ($hh.disks -gt $shown) { & $txt "<b>+$($hh.disks - $shown)</b>" ($hx + 24 + $shown * 30) ($hy + 112) 40 16 "fontSize=13;fontColor=#33506e;" }
                }
                if ($hh.note) { & $txt "<b>⚠ $(ConvertTo-XmlText $hh.note)</b>" ($hx + 150) ($hy + 88 + $bh - 16) 162 14 "align=right;fontSize=10.5;fontColor=#c0264f;" }
                & $addCell "<b><font color='#0f8a62'>vSAN</font></b> $(ConvertTo-XmlText $(if ($hh.vsan) { $hh.vsan } else { 'no vSAN VMkernel adapter' }))" "rounded=1;arcSize=10;html=1;align=left;spacingLeft=12;fillColor=#ffffff;strokeColor=#b8c7d6;fontSize=11;fontColor=#0a2540;" ($hx + 12) ($hy + $ch - 36) 300 26
                & $addCell "" "fillColor=$(if ($hh.vsan) { '#19c98f' } else { '#ff5c8a' });strokeColor=none;" ($hx + 12) ($hy + $ch - 36) 5 26
            }
            # Network on one row
            $sy = $top + $zhMax + 22; $si = 0
            foreach ($s in $z.slots) {
                $sx = $x0 + 40 + $si * 230; $si++
                $col = $colors[$s.k]; if (-not $col) { $col = $colors.mgmt }
                $tot = [int]$s.n + [int]$s.sb
                for ($k = 0; $k -lt $tot; $k++) {
                    $dash = if ($k -ge $s.n) { "dashed=1;dashPattern=3 2;" } else { "" }
                    & $addEdge ($sx + $k * 14) $sy ($sx + $k * 14) ($sy + 70) "endArrow=block;startArrow=block;endFill=1;startFill=1;endSize=4;startSize=4;strokeWidth=5;strokeColor=$col;$dash"
                }
                $tx = $sx + $tot * 14 + 6
                & $txt "<b>$($s.n) × $(Get-SpeedText $s.spd)</b>$(if ($s.sb) { " <font style='font-size:11px'>+ $($s.sb) standby</font>" })<br>$(ConvertTo-XmlText (@($s.svc) -join ' · '))<br><font color='#6f8aa6' style='font-size:10px'>$(ConvertTo-XmlText (@($s.vmks) -join ', '))</font>" $tx ($sy + 12) (206 - $tot * 14) 54 "fontSize=11.5;"
                $ys = $sy + 92; $names = @($s.sw)
                if (-not $names.Count) {
                    $lbl = if ($m.mode -eq '2-node' -and $s.k -eq 'vsan') { 'direct connect? no switch seen' } else { 'switch not seen (no CDP / LLDP)' }
                    & $addCell (ConvertTo-XmlText $lbl) "rounded=1;dashed=1;html=1;fillColor=none;strokeColor=$col;fontSize=11;fontColor=#33506e;" ($sx - 8) $ys 206 24
                } else {
                    $kk = [math]::Min(3, $names.Count)
                    for ($k = 0; $k -lt $kk; $k++) {
                        $nm = if ($names[$k] -match '^\d+\.\d+\.\d+\.\d+$') { $names[$k] } else { ($names[$k] -split '\.')[0] }
                        & $addCell "<b>$(ConvertTo-XmlText $nm)</b>" "rounded=1;arcSize=15;html=1;align=left;spacingLeft=8;fillColor=#d2561f;strokeColor=#8a3412;fontColor=#ffffff;fontSize=12;" ($sx - 8) ($ys + $k * 30) 206 24 "$($names[$k]) (CDP / LLDP)"
                    }
                    if ($names.Count -gt $kk) { & $txt "+ $($names.Count - $kk) more" ($sx - 8) ($ys + $kk * 30) 206 16 "fontSize=11;fontColor=#33506e;" }
                }
            }
            $swRows = (@($z.slots | ForEach-Object { [math]::Min(3, @($_.sw).Count) + $(if (@($_.sw).Count -gt 3) { 1 } else { 0 }) }) + 1 | Measure-Object -Maximum).Maximum
            $maxY = [math]::Max($maxY, $sy + 92 + $(if (@($z.slots).Count) { $swRows * 30 } else { 0 }))
            if ($m.witness) {
                $tcx = $x0 + $q.zw / 2
                $fx = if ($tcx -lt $cxw) { $cxw - 120 } elseif ($tcx -gt $cxw) { $cxw + 120 } else { $cxw }
                & $addEdge $fx 152 $tcx $top "endArrow=none;dashed=1;dashPattern=3 2;strokeWidth=4;strokeColor=#8a4fd0;"
            }
            $zx += $q.zw + 60
        }
        # Datastore banner
        $view = $m.views[0]
        $hasWi = $view.use -and $null -ne $view.wt
        $usable = if ($hasWi) { $view.wt } else { [math]::Max(0.0, ($m.raw - $m.reserve) * $view.f) }
        $by = $maxY + 30; $bw = $diagW - 40
        if ($m.co) {
            $left = "<font style='font-size:24px'><b>Remote vSAN datastore$(if ($m.ds) { ' · ' + (ConvertTo-XmlText $m.ds) })</b></font><br>Served by cluster $(if ($m.owner) { ConvertTo-XmlText $m.owner } else { 'of another vCenter (not collected)' })$(if ($m.arch) { " · $($m.arch)" })$(if ($m.ownerMode) { " · $($m.ownerMode.ToLower())" })<br>This cluster: compute only (vSAN client) · $(@($m.hosts).Count) hosts<br><b>No local vSAN disk: capacity and policies are the server cluster ones</b>"
        } else {
        $left = "<font style='font-size:24px'><b>vSAN datastore$(if ($m.ds) { ' · ' + (ConvertTo-XmlText $m.ds) })</b></font><br>Type: $($m.arch) · $($m.mode.ToLower()) · $(@($m.hosts).Count) hosts$(if ($m.witness) { ' + witness' })<br>Raw: $(& $tb $m.raw) · reserve $(& $tb $m.reserve) (estimate)<br>"
        $left += if ($view.f -or $hasWi) { "<b>Usable, $(ConvertTo-XmlText $view.l)$(if ($view.use) { " (in use, $($view.vms) VMs)" }): $(& $tb $usable)$(if (-not $hasWi) { ' (estimate)' })</b>" } else { "<b>$(ConvertTo-XmlText $view.l): $(ConvertTo-XmlText $view.why)</b>" }
        if ($hasWi -and $null -ne $view.wf) { $left += "<br><font style='font-size:12px'>vCenter what-if for this policy: $(& $tb $view.wf) free</font>" }
        }
        $featHtml = "<b><u>Features</u></b><br>" + ((@($m.feat) | ForEach-Object { if ($_[1]) { "✔ $(ConvertTo-XmlText $_[0])" } else { "<font color='#c9def2'>✖ $(ConvertTo-XmlText $_[0])</font>" } }) -join '<br>')
        $pols = @($m.views | Where-Object { $_.use })
        $polHtml = "<b><u>Policies in use</u></b><br>" + $(if ($m.co) { "see the server cluster" } elseif ($pols.Count) { (@($pols | Select-Object -First 6 | ForEach-Object { "$(ConvertTo-XmlText $_.l) · $(ConvertTo-XmlText $_.prot) · $($_.vms) VMs" }) -join '<br>') } else { "not collected" })
        if (@($m.clients).Count) { $polHtml += "<br><br><b><u>Also mounted by (compute only)</u></b><br>" + (@($m.clients | Select-Object -First 4 | ForEach-Object { "$(ConvertTo-XmlText $_.id)$(if ($_.h) { " · $($_.h) hosts" })" }) -join '<br>') }
        $wide = $bw -ge 1300
        $bh = if ($wide) { 240 } else { 400 }
        if ($m.co) {
            & $addCell "" "rounded=1;arcSize=20;fillColor=#1f7f86;strokeColor=none;" 20 $by $bw $bh
            & $addCell "" "rounded=1;arcSize=18;fillColor=none;strokeColor=#ffffff;strokeWidth=4;dashed=1;dashPattern=4 3;" 28 ($by + 8) ($bw - 16) ($bh - 16)
            & $addCell "<b>REMOTE DATASTORE</b>" "rounded=1;arcSize=50;fillColor=#ffffff;strokeColor=#1f7f86;strokeWidth=3;fontColor=#1f7f86;fontSize=13;html=1;" 64 ($by - 15) 230 30
        } else {
            & $addCell "" "rounded=1;arcSize=20;fillColor=#4a90d0;strokeColor=none;" 20 $by $bw $bh
        }
        & $txt $left 70 ($by + 20) $(if ($wide) { $bw * 0.45 - 60 } else { $bw - 100 }) 160 "fontColor=#ffffff;fontSize=15;"
        if ($m.total) {
            $usedTb = $m.total - $m.free; $ratioU = [math]::Min(1.0, $usedTb / $m.total)
            $bx = 70; $bwid = [math]::Min(560, $(if ($wide) { $bw * 0.45 } else { $bw }) - 70); $yb = $by + $(if ($hasWi -and $null -ne $view.wf) { 176 } else { 156 })
            $fill = if ($m.errAt -and $usedTb -ge $m.errAt) { '#ff5c8a' } elseif ($m.warnAt -and $usedTb -ge $m.warnAt) { '#ffd166' } else { '#ffffff' }
            & $txt "<b>Usage (vCenter) · total $(& $tb $m.total)$(if ($m.ratio) { " · efficiency $($m.ratio)×" })</b>" $bx ($yb - 20) $bwid 16 "fontColor=#ffffff;fontSize=13;"
            & $addCell "" "rounded=1;arcSize=20;fillColor=#ffffff;opacity=25;strokeColor=#ffffff;" $bx $yb $bwid 24
            & $addCell "" "rounded=1;arcSize=20;fillColor=$fill;strokeColor=none;" $bx $yb ([math]::Max(4, $bwid * $ratioU)) 24
            & $txt "<b>used $(& $tb $usedTb) ($([math]::Round($ratioU * 100)) %)</b>" ($bx + 6) ($yb + 4) ($bwid / 2) 16 "fontSize=12;"
            & $txt "<b>free $(& $tb $m.free)</b>" ($bx + $bwid / 2) ($yb + 4) ($bwid / 2 - 6) 16 "fontSize=12;align=right;"
            foreach ($tick in @(@($m.warnAt, '#ffd166', 'warning'), @($m.errAt, '#ff5c8a', 'error'))) {
                if (-not $tick[0] -or $tick[0] -gt $m.total) { continue }
                $tx2 = $bx + $bwid * $tick[0] / $m.total
                & $addEdge $tx2 ($yb - 6) $tx2 ($yb + 1) "endArrow=none;strokeWidth=3;strokeColor=$($tick[1]);"
                & $addEdge $tx2 ($yb + 23) $tx2 ($yb + 30) "endArrow=none;strokeWidth=3;strokeColor=$($tick[1]);"
                & $txt "<b>$($tick[2]) $(& $tb $tick[0])</b>" ($tx2 - 60) ($yb + 30) 120 14 "fontSize=11;align=center;fontColor=#0a2540;labelBackgroundColor=$($tick[1]);"
            }
        }
        & $txt $featHtml $(if ($wide) { $bw * 0.48 } else { 70 }) ($by + $(if ($wide) { 24 } else { 224 })) 300 150 "fontColor=#ffffff;fontSize=13;"
        & $txt $polHtml $(if ($wide) { $bw * 0.72 } else { 380 }) ($by + $(if ($wide) { 24 } else { 224 })) $(if ($wide) { $bw * 0.28 - 40 } else { $bw - 380 }) 150 "fontColor=#ffffff;fontSize=13;"
        & $txt "<b>Made by valentin@vcollin.com · © $year Valentin Collin</b>" ($diagW - 420) ($by + $bh + 12) 404 18 "align=right;fontSize=12.5;fontColor=#6f8aa6;"

        $xml = "<mxfile host=`"New-VsanLldDiagram`" version=`"$ScriptVersion`"><diagram id=`"vsan`" name=`"$(ConvertTo-XmlText $m.id)`"><mxGraphModel dx=`"$diagW`" dy=`"$($by + $bh + 40)`" grid=`"0`" gridSize=`"10`" guides=`"1`" tooltips=`"1`" connect=`"0`" arrows=`"0`" fold=`"1`" page=`"0`" pageScale=`"1`" math=`"0`" shadow=`"0`"><root><mxCell id=`"0`"/><mxCell id=`"1`" parent=`"0`"/>$($cells.ToString())</root></mxGraphModel></diagram></mxfile>"
        Write-Utf8File "$base.drawio" $xml
        $written.Add("$base.drawio")
    }
    #endregion

    if ($PassThru) {
        [PSCustomObject]@{
            Cluster      = $m.id
            Architecture = $m.arch
            Mode         = $m.mode
            Hosts        = @($m.hosts).Count
            Vendors      = (@($m.hosts | ForEach-Object { $_.vendor.n } | Sort-Object -Unique) -join ', ')
            File         = $m.file
            Warnings     = @($m.finds | Where-Object { $_.l -eq 'warn' }).Count
            Findings     = @($m.finds | Where-Object { $_.l -eq 'warn' } | ForEach-Object { $_.t })
            Html         = $(if ($Format -contains 'Html') { "$base.html" } else { "" })
            DrawIo       = $(if ($Format -contains 'DrawIo') { "$base.drawio" } else { "" })
        }
    }
}

foreach ($f in $written) { Write-Log "Written: $f" "SUCCESS" }

#endregion

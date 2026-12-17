<#
.SYNOPSIS
    Draws the network low-level design (LLD) of a vSphere cluster from the CSV reports of
    Get-VdsNetworkMap.ps1: ESXi hosts, vmnics, VDS / vSS uplinks, CDP / LLDP neighbor switches
    and ports, VMkernel adapters with their services, active / standby paths, link speed and sites.
    Writes an interactive HTML page and an editable draw.io file per cluster.

.DESCRIPTION
    Works offline: it only reads the CSV files written by Get-VdsNetworkMap.ps1 (no vCenter
    connection, no PowerCLI). The CSV files can come from another environment.

    For every cluster found in the reports, the script:
      1. Groups the vmnics of each host by switch (VDS, Standard vSwitch, unused)
      2. Places the neighbor switches (CDP / LLDP) above the hosts, with one marker per port
      3. Finds the traffic carried by each cable, from the VMkernel adapters of the switch and
         their active / standby uplinks:
           solid line   = active uplink
           dashed line  = standby uplink
           dotted line  = inferred (no teaming in the reports: NSX TEP, Standard vSwitch)
         Line color = traffic (Management, vMotion, vSAN, NSX TEP...), line width = link speed.
      4. Assigns each host and switch to a site, in this order:
           -SiteMap file (host or switch name -> site), then the vSAN fault domain of the host
           (VsanFaultDomain column, Get-VdsNetworkMap 1.1.0+), then -SiteRegex on the switch name,
           then automatic detection: hosts and switches cabled together form one site, named
           after the switch name token that differs between sites ("SW-NLDW6_1_05_A" -> NLDW6).
           Automatic detection sees each separate switch group as a site: with several racks
           on separate leaf pairs in one site, use -SiteMap or -SiteRegex, or -NoSiteAutoDetect.
         Sites are drawn as colored bands. With two sites (stretched cluster), the second site
         is drawn below the first one, mirrored: the switches of both sites face each other on
         each side of a separator, joined through an inter-site cloud (DCI / WAN, drawn as a
         reminder only: vCenter does not see it). With three sites or more, sites are side by
         side, joined by a dotted inter-site link.
      5. Keeps large clusters readable: above -MaxHostsPerSite hosts (default 4) in a site,
         hosts with the same network configuration (switches, uplinks, speeds, neighbor
         switches, VMkernel adapters, VLANs, MTU, teaming; not IPs or switch ports) are drawn
         once, as a "Standard node xN" card. Switch port labels then show "+N". Every host and
         port stays listed in the cabling table of the HTML page.
      6. Shows interface types: vmnic and switch port color = link speed (1G, 10G, 25G, 40/50G,
         100G), red border = link down, dashed border = USB NIC (BMC). A badge C1, C2... on each
         vmnic gives its physical card, found from the PCI address (PciSlot column): ports of
         one card share domain:bus:device and differ by function (0000:1a:00.0 / .1 / .2...).
      7. Runs a few checks: switch redundancy per VDS, link down, link up without neighbor,
         VMkernel adapter without service, MTU (VMkernel vs switch vs physical port), mixed
         link speeds on one VDS, VDS with every uplink on one physical card (a card failure
         takes all of them down).

    Output files, per cluster, in -OutputFolder:
      <prefix>-<cluster>-LLD.html    self-contained page: diagram with zoom and pan, filter
                                     per traffic, host picker (standard nodes or every host,
                                     first N per site, hosts chosen one by one), tooltips,
                                     check results. Opens in any browser, offline.
      <prefix>-<cluster>-LLD.drawio  editable diagram for draw.io / diagrams.net
                                     (export to PNG, PDF, SVG or Visio from there)

.PARAMETER InputPath
    The reports of Get-VdsNetworkMap.ps1. One of:
      - a folder: the most recent *-Uplinks.csv in it is used, with the matching -VMkernel.csv
      - one of the CSV files (-Uplinks.csv, -VMkernel.csv or -PortGroups.csv)
      - the file prefix, e.g. C:\Reports\VdsNetworkMap-20261216-091821
    Default: current folder.

.PARAMETER ClusterName
    Clusters to draw (wildcards accepted). Default: every cluster in the reports.

.PARAMETER SiteMap
    CSV file (";" or "," delimiter) with the columns Name and Site. Name is a host name
    (FQDN or short name) or a neighbor switch name; wildcards are accepted, first match wins.

.PARAMETER SiteRegex
    Regular expression applied to the neighbor switch name; the first capture group is the
    site. Example: '^SW-([^_]+)_' gives "NLDW6" for "SW-NLDW6_1_05_A".

.PARAMETER NoSiteAutoDetect
    Do not detect sites from the cabling and the switch names.

.PARAMETER MaxHostsPerSite
    Hosts drawn per site before identical hosts are grouped as standard nodes. Default 4.
    0 = always draw every host. Applies to the draw.io file and to the first view of the HTML
    page; in the HTML page, the host picker can still show every host or a chosen subset.

.PARAMETER Format
    Html, DrawIo, or both (default).

.PARAMETER OutputFolder
    Folder for the output files. Default: folder of the input reports. Created if missing.

.PARAMETER FilePrefix
    File name prefix. Default: prefix of the input reports.

.PARAMETER PassThru
    Also return one object per cluster (Cluster, Hosts, Sites, Warnings, Findings, Html,
    DrawIo). Used by Get-VcfNetworkMap.ps1 to build its index page.

.EXAMPLE
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports

    Uses the latest Get-VdsNetworkMap reports in C:\Reports, one HTML + one draw.io per cluster.

.EXAMPLE
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports\VdsNetworkMap-20261216-091821-Uplinks.csv -ClusterName "wld01-cl01" -SiteRegex '^SW-([^_]+)_'

    One cluster, site taken from the switch names.

.EXAMPLE
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports -MaxHostsPerSite 0

    Draws every host, even on a large cluster (no standard node).

.EXAMPLE
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports -SiteMap .\sites.csv -Format Html

    Sites from a mapping file, HTML only. sites.csv:
        Name;Site
        sw-par-*;Paris
        sw-lyo-*;Lyon
        esx0[1-4]*;Paris

.EXAMPLE
    .\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01" -OutputFolder C:\Reports -FilePrefix wld01
    .\New-VdsLldDiagram.ps1 -InputPath C:\Reports\wld01

    Collect, then draw.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.2.2
    Changelog:
      1.2.2 (2026-12-17) - Passive (standby) uplinks: longer dashes, scaled to the line width,
                           so they read as dashes at any zoom (HTML and draw.io); legend drawn
                           with line samples (active, passive, inferred).
      1.2.1 (2026-12-16) - Cables drawn over the hosts and switches (draw.io and HTML): they no
                           longer pass behind the ESXi frame before reaching the vmnic.
      1.2.0 (2026-12-16) - HTML page: zoom (mouse wheel, double-click, + / - / Width / Fit / 1:1
                           buttons, keys + - 0) and pan (drag). Host picker: standard nodes or
                           every host, first N hosts per site, or hosts chosen one by one; the
                           diagram and the cabling table are redrawn with the chosen hosts.
      1.1.0 (2026-12-16) - Vendor: server vendor and model on each host (pill in the vendor color,
                           HostVendor / HostModel columns of Get-VdsNetworkMap 1.2.0+), switch
                           vendor from CDP / LLDP (switch drawn in the vendor color).
      1.0.2 (2026-12-16) - Signature "Made by valentin@vcollin.com" and copyright on the diagram
                           (HTML and draw.io) and in the page footer.
      1.0.1 (2026-12-16) - Fix: error "op_Multiply" (or wrong layout) on the second cluster when
                           one input holds several clusters: loop variables overwrote layout constants.
      1.0.0 (2026-12-16) - First version: HTML and draw.io LLD from the Get-VdsNetworkMap CSV
                           reports, traffic colors, link speed, active / standby / inferred paths,
                           sites (mapping file, vSAN fault domain, switch name regex, automatic
                           detection), two-site mirrored layout with inter-site cloud, standard
                           nodes above -MaxHostsPerSite, interface colors by speed, physical card badges and
                           card redundancy check, cabling table,
                           checks.

    Windows PowerShell 5.1 or PowerShell 7+. No module needed.
    The teaming of NSX TEP adapters is set in the NSX uplink profile, not visible in vCenter:
    their path is drawn as inferred on every uplink of the VDS.
    A VLAN or teaming override on an individual distributed port is not in the reports.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false, Position = 0)]
    [string]$InputPath = ".",

    [Parameter(Mandatory = $false)]
    [string[]]$ClusterName,

    [Parameter(Mandatory = $false)]
    [string]$SiteMap,

    [Parameter(Mandatory = $false)]
    [string]$SiteRegex,

    [Parameter(Mandatory = $false)]
    [switch]$NoSiteAutoDetect,

    [Parameter(Mandatory = $false)]
    [ValidateRange(0, 100)]
    [int]$MaxHostsPerSite = 4,

    [Parameter(Mandatory = $false)]
    [ValidateSet("Html", "DrawIo")]
    [string[]]$Format = @("Html", "DrawIo"),

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder,

    [Parameter(Mandatory = $false)]
    [string]$FilePrefix,

    [Parameter(Mandatory = $false)]
    [switch]$PassThru,

    # Internal: return the layout model of each cluster, write no file (used for the host picker)
    [Parameter(Mandatory = $false, DontShow)]
    [switch]$ModelOnly
)

$ScriptVersion = "1.2.2"

#region --- Helper Functions ---

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    if ($ModelOnly -and $Level -ne 'ERROR') { return }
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
    $first = Get-Content -Path $Path -TotalCount 1 -Encoding UTF8
    $delim = if ($first -match ';') { ';' } else { ',' }
    return @(Import-Csv -Path $Path -Delimiter $delim -Encoding UTF8)
}

# "SW-A(SAL2045VX69)" -> "SW-A"
function Get-SwitchName {
    param([string]$Name)
    return ($Name -replace '\([^)]*\)\s*$', '').Trim()
}

function Get-ShortPort {
    param([string]$Port)
    $p = $Port -replace '^HundredGigE', 'Hu' -replace '^FortyGigabitEthernet', 'Fo' -replace '^TwentyFiveGigE', 'Twe'
    $p = $p -replace '^TenGigabitEthernet', 'Te' -replace '^GigabitEthernet', 'Gi' -replace '^Ethernet', 'Eth'
    return $p
}

function Get-SpeedText {
    param([int]$SpeedMb)
    if ($SpeedMb -le 0) { return "down" }
    if ($SpeedMb -ge 1000) { return "$([math]::Round($SpeedMb / 1000, 1))G" }
    return "$($SpeedMb)M"
}

# Line width from the link speed: 100M ~1.3, 1G 1.7, 10G 3.4, 25G 4.1, 100G 5.1
function Get-LineWidth {
    param([int]$SpeedMb)
    $w = [math]::Log10([math]::Max($SpeedMb, 100) / 100) * 1.7
    return [math]::Round([math]::Max(1.3, $w), 2)
}

# Traffic categories of a VMkernel adapter, most important first
function Get-VmkCategory {
    param($Vmk, [bool]$OnBmcSwitch)
    $s = "$($Vmk.Services)".ToLower()
    $cats = [System.Collections.Generic.List[string]]::new()
    if ($s -match 'management')                     { $cats.Add('mgmt') }
    if ($s -match 'vmotion' -or $Vmk.TcpIpStack -eq 'vmotion') { $cats.Add('vmotion') }
    if ($s -match 'vsan')                           { $cats.Add('vsan') }
    if ($Vmk.TcpIpStack -eq 'vxlan' -or $s -match 'vnetworking') { $cats.Add('tep') }
    if ($s -match 'replication')                    { $cats.Add('vr') }
    if ($s -match 'faulttolerance')                 { $cats.Add('ft') }
    if ($s -match 'nvme')                           { $cats.Add('nvme') }
    if ($s -match 'provisioning')                   { $cats.Add('prov') }
    if ($cats.Count -eq 0) {
        if ($Vmk.TcpIpStack -eq 'hyperbus') { $cats.Add('local') }
        elseif ($OnBmcSwitch)               { $cats.Add('bmc') }
        elseif ($s)                         { $cats.Add('other') }
        else                                { $cats.Add('unk') }
    }
    return , $cats.ToArray()
}

function Get-MappedSite {
    param([string[]]$Names)
    foreach ($mapRow in $script:siteRows) {
        foreach ($n in $Names) {
            if ($n -and $n -like $mapRow.Name) { return "$($mapRow.Site)" }
        }
    }
    return ""
}

function Get-Majority {
    param([string[]]$Values)
    $v = @($Values | Where-Object { $_ })
    if ($v.Count -eq 0) { return "" }
    return ($v | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
}

# Color of a vmnic / switch port by link speed
function Get-SpeedClass {
    param([int]$SpeedMb, [bool]$Up)
    if (-not $Up -or $SpeedMb -le 0) { return @{ Key = 'down'; Color = '#e5e7eb'; Label = 'Down' } }
    if ($SpeedMb -le 1000)  { return @{ Key = '1g';   Color = '#d5dde6'; Label = '1G or less' } }
    if ($SpeedMb -le 10000) { return @{ Key = '10g';  Color = '#8fd3ff'; Label = '10G' } }
    if ($SpeedMb -le 25000) { return @{ Key = '25g';  Color = '#7ee0b5'; Label = '25G' } }
    if ($SpeedMb -le 50000) { return @{ Key = '50g';  Color = '#ffd166'; Label = '40/50G' } }
    return @{ Key = '100g'; Color = '#f4a6d7'; Label = '100G+' }
}

# Physical card of a vmnic from its PCI address: the ports of one card share the
# domain:bus:device part and differ by function ("0000:1a:00.2" -> "0000:1a:00")
function Get-CardKey {
    param([string]$PciSlot)
    if (-not $PciSlot) { return "" }
    return ($PciSlot.Trim() -replace '\.[0-9a-fA-F]+$', '')
}

# Network signature of a host: two hosts with the same signature are drawn once
# ("standard node"). IPs, MACs and switch ports are left out on purpose.
function Get-HostSignature {
    param($HostUplinks, $HostVmks)
    $parts = @($HostUplinks | Sort-Object Switch, Uplink, Vmnic | ForEach-Object {
        "$($_.SwitchType)|$($_.Switch)|$($_.SwitchMtu)|$($_.Uplink)|$($_.Vmnic)|$($_.SpeedMb)|$($_.LinkUp)|$(Get-SwitchName $_.NeighborSwitch)|$($_.CdpMtu)|$(Get-CardKey $_.PciSlot)"
    })
    $parts += @($HostVmks | Sort-Object Vmk | ForEach-Object {
        $pg = if ("$($_.PortGroup)".StartsWith('(port ')) { 'distributed port' } else { "$($_.PortGroup)" }
        (@($_.Vmk, $_.Services, $_.TcpIpStack, $_.Switch, $pg, $_.Vlan, $_.Mtu, $_.ActiveUplinks, $_.StandbyUplinks, $_.Dhcp) -join '|')
    })
    return ($parts -join ';')
}

# Automatic site detection from the cabling: hosts and switches that are connected together
# form one group (a site); the site name is the first switch name token that is the same
# for every switch of a group and different between groups ("SW-NLDW6_1_05_A" -> "NLDW6").
function Get-AutoSwitchSite {
    param($Rows, [string[]]$Switches)
    $result = @{}
    if (-not $Switches -or $Switches.Count -eq 0) { return $result }
    $adj = @{}
    foreach ($r in $Rows) {
        if (-not $r.NeighborSwitch) { continue }
        $s = "s:" + (Get-SwitchName $r.NeighborSwitch); $h = "h:" + $r.VMHost
        foreach ($pair in @(@($s, $h), @($h, $s))) {
            if (-not $adj.ContainsKey($pair[0])) { $adj[$pair[0]] = [System.Collections.Generic.HashSet[string]]::new() }
            [void]$adj[$pair[0]].Add($pair[1])
        }
    }
    $comp = @{}; $n = 0
    foreach ($k in @($adj.Keys | Sort-Object)) {
        if ($comp.ContainsKey($k)) { continue }
        $n++; $comp[$k] = $n
        $q = [System.Collections.Generic.Queue[string]]::new(); $q.Enqueue($k)
        while ($q.Count -gt 0) {
            $c = $q.Dequeue()
            foreach ($nb in $adj[$c]) { if (-not $comp.ContainsKey($nb)) { $comp[$nb] = $n; $q.Enqueue($nb) } }
        }
    }
    $tok = @{}
    foreach ($s in $Switches) { $tok[$s] = @($s -split '[-_.\s]+' | Where-Object { $_ }) }
    $groups = @($Switches | Group-Object { $comp["s:$_"] } | Sort-Object { ($_.Group | Sort-Object | Select-Object -First 1) })
    $maxLen = ($Switches | ForEach-Object { $tok[$_].Count } | Measure-Object -Maximum).Maximum
    $generic = '^(sw|switch|leaf|tor|spine|core|bl|lf|n\d+k|\d{1,2}|[a-d])$'
    for ($i = 0; $i -lt $maxLen; $i++) {
        $vals = @(); $ok = $true
        foreach ($g in $groups) {
            $u = @($g.Group | ForEach-Object { $t = $tok[$_]; if ($i -lt $t.Count) { $t[$i] } else { '' } } | Sort-Object -Unique)
            if ($u.Count -ne 1 -or -not $u[0]) { $ok = $false; break }
            $vals += $u[0]
        }
        if (-not $ok) { continue }
        if ($groups.Count -eq 1 -and $vals[0] -match $generic) { continue }
        if (@($vals | Sort-Object -Unique).Count -ne $groups.Count) { continue }
        for ($j = 0; $j -lt $groups.Count; $j++) { foreach ($s in $groups[$j].Group) { $result[$s] = $vals[$j] } }
        return $result
    }
    if ($groups.Count -gt 1) {
        for ($j = 0; $j -lt $groups.Count; $j++) { foreach ($s in $groups[$j].Group) { $result[$s] = "Site $($j + 1)" } }
    }
    return $result
}

function ConvertTo-XmlText {
    param([string]$Text)
    return [System.Security.SecurityElement]::Escape("$Text")
}

function Write-Utf8File {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

#endregion

#region --- Vendors ---

# Vendor of a server (HostVendor / HostModel columns) or of a switch (CDP platform and software,
# LLDP system description). Colors are approximate brand colors: edit this table to adjust a
# color or to add a vendor. The first match wins.
$VendorTable = @(
    @{ Name = 'Dell';       Color = '#0076CE'; Server = 'dell';                   Switch = 'dell|os10|force10|powerswitch' }
    @{ Name = 'Aruba';      Color = '#FF8300'; Server = '';                       Switch = 'aruba' }
    @{ Name = 'HPE';        Color = '#01A982'; Server = 'hpe|hewlett';            Switch = 'hewlett|hpe|comware|flexfabric' }
    @{ Name = 'Lenovo';     Color = '#E2231A'; Server = 'lenovo';                 Switch = 'lenovo|cnos' }
    @{ Name = 'Cisco';      Color = '#049FD9'; Server = 'cisco';                  Switch = 'cisco|nx-os|ios-xe|^n\dk-|^ws-c|^c9\d{3}' }
    @{ Name = 'Arista';     Color = '#1F3A68'; Server = '';                       Switch = 'arista|\beos\b|^dcs-' }
    @{ Name = 'Juniper';    Color = '#84B135'; Server = '';                       Switch = 'juniper|junos|^qfx|^ex\d{4}' }
    @{ Name = 'NVIDIA';     Color = '#76B900'; Server = 'nvidia';                 Switch = 'nvidia|mellanox|cumulus|onyx|^m?sn\d{4}' }
    @{ Name = 'Huawei';     Color = '#C7000B'; Server = 'huawei|xfusion';         Switch = 'huawei|\bvrp\b|^ce\d{4}' }
    @{ Name = 'Extreme';    Color = '#6E2C91'; Server = '';                       Switch = 'extreme|\bexos\b|\bvoss\b' }
    @{ Name = 'Supermicro'; Color = '#1D4F91'; Server = 'supermicro|super micro'; Switch = 'supermicro' }
    @{ Name = 'Fujitsu';    Color = '#E60012'; Server = 'fujitsu';                Switch = '' }
    @{ Name = 'Inspur';     Color = '#0068B7'; Server = 'inspur';                 Switch = '' }
    @{ Name = 'Intel';      Color = '#0071C5'; Server = 'intel';                  Switch = '' }
    @{ Name = 'VMware';     Color = '#0091DA'; Server = 'vmware';                 Switch = 'vmware' }
    @{ Name = 'SONiC';      Color = '#3B5998'; Server = '';                       Switch = 'sonic' }
)

# Dark text on a light color, white text on a dark one
function Get-TextColor {
    param([string]$Hex)
    $h = $Hex.TrimStart('#')
    $r = [Convert]::ToInt32($h.Substring(0, 2), 16); $g = [Convert]::ToInt32($h.Substring(2, 2), 16); $b = [Convert]::ToInt32($h.Substring(4, 2), 16)
    if ((0.299 * $r + 0.587 * $g + 0.114 * $b) / 255 -gt 0.6) { return '#0a2540' }
    return '#ffffff'
}

# Switch model from an LLDP system description:
# "Arista Networks EOS version 4.30.1F running on an Arista DCS-7050SX3-48YC8" -> DCS-7050SX3-48YC8
function Get-SwitchModel {
    param([string]$Description)
    if (-not $Description) { return "" }
    $m = [regex]::Match($Description, '(?i)running on (an? )?(.+)$')
    $t = if ($m.Success) { $m.Groups[2].Value } else { ($Description -split ',')[0] }
    foreach ($v in $VendorTable) { $t = $t -replace "(?i)\b$($v.Name)\b( Networks| Inc\.?)?", '' }
    return $t.Trim()
}

function Get-Vendor {
    param([string]$Text, [ValidateSet('Server', 'Switch')][string]$Kind)
    if (-not "$Text".Trim()) { return $null }
    foreach ($v in $VendorTable) {
        $pattern = $v[$Kind]
        if ($pattern -and $Text -match "(?i)$pattern") { return [ordered]@{ n = $v.Name; c = $v.Color; tc = (Get-TextColor $v.Color) } }
    }
    return $null
}

#endregion

#region --- Traffic categories ---

# Badge colors of the physical cards (C1, C2...)
$CardColors = @('#0a2540', '#c2410c', '#7c3aed', '#047857', '#b91c1c', '#0369a1')

$Categories = [ordered]@{
    mgmt    = @{ Color = '#3b8bff'; Label = 'Management' }
    vmotion = @{ Color = '#ffb020'; Label = 'vMotion' }
    vsan    = @{ Color = '#19c98f'; Label = 'vSAN' }
    tep     = @{ Color = '#b86bff'; Label = 'NSX TEP' }
    vr      = @{ Color = '#00c2d1'; Label = 'Replication' }
    ft      = @{ Color = '#ff7a45'; Label = 'Fault Tolerance' }
    nvme    = @{ Color = '#d4c21a'; Label = 'NVMe/TCP' }
    prov    = @{ Color = '#8fa0ff'; Label = 'Provisioning' }
    other   = @{ Color = '#a9b7c6'; Label = 'Other service' }
    bmc     = @{ Color = '#7f93a8'; Label = 'BMC' }
    local   = @{ Color = '#56708a'; Label = 'Internal' }
    unk     = @{ Color = '#ff5c8a'; Label = 'No service' }
    none    = @{ Color = '#9aa8b6'; Label = 'No VMkernel' }
}

#endregion

#region --- HTML template ---

# Self-contained page: the model (JSON) is drawn as SVG by the inline script. No external
# resource is needed, the page works offline.
$HtmlTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__TITLE__</title>
<style>
:root{color-scheme:light dark;--bg:light-dark(#ffffff,#071a2e);--ink:light-dark(#0a2540,#e8f2fb);--mute:light-dark(#4b6178,#9cb3c9);--line:light-dark(#d8e2ec,#1d3a57);--sea:#0a2540}
*{box-sizing:border-box;min-width:0}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 "Segoe UI",system-ui,sans-serif}
header{background:var(--sea);color:#fff;padding:20px 24px 4px}
h1{font-weight:300;font-size:34px;line-height:1.1;margin:0 0 6px}
header p{color:#c9e4f7;margin:0 0 10px;font-size:14px}
.bar{display:flex;flex-wrap:wrap;gap:8px;padding:8px 0 14px}
.bar button{font:600 13px "Segoe UI",sans-serif;min-height:38px;padding:0 14px;border-radius:19px;border:1px solid #2c4d70;background:#0f3157;color:#fff;cursor:pointer;display:flex;gap:8px;align-items:center}
.bar button[aria-pressed=true]{background:#fff;color:var(--sea)}
.bar button:focus-visible{outline:3px solid #ff5c8a;outline-offset:2px}
.bar i{width:22px;height:4px;border-radius:2px;display:inline-block}
.stage{position:relative;background:#f3f6fa;overflow:hidden;border-bottom:1px solid #d8e2ec;touch-action:none;cursor:grab;height:70vh}
.stage.drag{cursor:grabbing}.stage:focus-visible{outline:3px solid #ff5c8a;outline-offset:-3px}
#svg{display:block;width:100%;height:100%;user-select:none}
.zoom{position:absolute;right:12px;top:12px;display:flex;gap:4px;align-items:center;background:#ffffff;border:1px solid #c9d6e3;border-radius:10px;padding:4px;box-shadow:0 2px 8px rgba(10,37,64,.15);cursor:default}
.zoom button{min-width:36px;height:34px;border:0;border-radius:7px;background:#eef3f8;color:#0a2540;font:600 15px "Segoe UI",sans-serif;cursor:pointer;padding:0 10px}
.zoom button:hover{background:#dbe7f3}.zoom button:focus-visible{outline:3px solid #ff5c8a}
.zoom .zp{min-width:52px;text-align:center;font:600 12.5px "Segoe UI",sans-serif;color:#33506e}
.zhint{position:absolute;left:12px;bottom:8px;font-size:12px;color:#6f8aa6;pointer-events:none;background:rgba(243,246,250,.85);padding:1px 6px;border-radius:6px}
.hp{display:flex;flex-wrap:wrap;gap:8px 12px;align-items:center;padding:10px 24px;background:#e8eff6;border-bottom:1px solid #d8e2ec;font-size:13.5px;color:#0a2540}
.hp button{font:600 13px "Segoe UI",sans-serif;min-height:32px;padding:0 12px;border-radius:16px;border:1px solid #9fb6cc;background:#fff;color:#0a2540;cursor:pointer}
.hp button[aria-pressed=true]{background:#0a2540;color:#fff;border-color:#0a2540}
.hp .seg{display:inline-flex;gap:4px}.hp input[type=number]{width:64px;font:inherit;padding:3px 6px;border:1px solid #9fb6cc;border-radius:6px}
.hp details{position:relative}.hp summary{cursor:pointer;font-weight:600;min-height:32px;display:flex;align-items:center;padding:0 12px;border:1px solid #9fb6cc;border-radius:16px;background:#fff}
.hp .hl{position:absolute;z-index:5;top:38px;left:0;background:#fff;border:1px solid #c9d6e3;border-radius:10px;box-shadow:0 6px 20px rgba(10,37,64,.2);padding:10px 12px;max-height:60vh;overflow:auto;display:flex;gap:16px;min-width:260px}
.hp fieldset{border:0;margin:0;padding:0;display:flex;flex-direction:column;gap:2px}.hp legend{font-weight:700;padding:0 0 4px}
.hp label{white-space:nowrap;display:flex;gap:6px;align-items:center}
.key{color:#33506e;font-size:13px;padding:8px 24px 14px;background:#f3f6fa;margin:0;display:flex;flex-wrap:wrap;gap:6px 18px;align-items:center}
.key s{display:inline-block;width:26px;height:14px;border-radius:3px;border:1px solid #0a2540;vertical-align:-2px;margin-right:6px;text-decoration:none}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;padding:5px 8px;border-bottom:1px solid var(--line)}th{color:var(--mute);font-weight:600}
.scroll{overflow-x:auto;max-height:520px}
main{padding:10px 24px 40px;max-width:1300px}
h2{font-size:24px;margin:26px 0 12px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,320px),1fr));gap:16px}
.f{border-left:4px solid var(--line);padding:2px 0 2px 12px}.f b{display:block}
.f.warn{border-color:#ff5c8a}.f.ok{border-color:#19c98f}
footer{color:var(--mute);font-size:12px;padding:0 24px 30px}
svg text{font-family:"Segoe UI",system-ui,sans-serif}
@media(prefers-reduced-motion:no-preference){svg [data-s]{transition:opacity .2s}}
</style></head><body>
<header><h1 id="ttl"></h1><p id="sub"></p><div class="bar" id="bar"></div></header>
<div class="hp" id="hp"></div>
<div class="stage" id="stage"><svg id="svg" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Network diagram"></svg><div class="zoom"><button data-z="out" title="Zoom out (-)" aria-label="Zoom out">&#8722;</button><span class="zp">100%</span><button data-z="in" title="Zoom in (+)" aria-label="Zoom in">+</button><button data-z="width" title="Fit to the window width">Width</button><button data-z="fit" title="Whole diagram (0)">Fit</button><button data-z="one" title="Actual size">1:1</button></div><div class="zhint">Wheel: zoom · drag: pan · double-click: zoom in (Shift: out)</div></div>
<div class="key" id="key"></div>
<main><h2>Checks</h2><div class="grid" id="finds"></div>
<h2>Cabling</h2><div class="scroll"><table><thead><tr><th>Host</th><th>vmnic</th><th>Switch</th><th>Uplink</th><th>Speed</th><th>Neighbor</th><th>Port</th><th>PCI</th><th>Driver</th><th>Site</th></tr></thead><tbody id="cab"></tbody></table></div></main>
<footer id="foot"></footer>
<script>
{
const M=__MODEL__;
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const L=M.legend,col=k=>(L[k]||{c:'#9aa8b6'}).c,lab=k=>(L[k]||{l:k}).l;
const CC=['#0a2540','#c2410c','#7c3aed','#047857','#b91c1c','#0369a1'],cardCol=id=>CC[(parseInt(String(id).slice(1))-1)%CC.length];
const sp=m=>m<=0?'down':m>=1000?(Math.round(m/100)/10)+'G':m+'M';
const arr=a=>a==null?[]:Array.isArray(a)?a:[a];
document.getElementById('ttl').textContent=M.title;
document.getElementById('sub').textContent=`Source: ${M.source} · generated ${M.generated}`;
document.getElementById('foot').innerHTML=`New-VdsLldDiagram ${esc(M.version)} · Made by <a href="mailto:valentin@vcollin.com">valentin@vcollin.com</a> · © ${esc(M.year)} Valentin Collin`;
const svg=document.getElementById('svg'),pz=PZ(svg,document.getElementById('stage'));
function draw(m){
const o=[],tint=['#e6f0fb','#f1e8fb','#e5f5ee','#fcefe2'],edge=['#3b78c4','#8a4fd0','#2f9a6c','#c9792e'];
arr(m.sites).forEach((s,i)=>o.push(`<rect x="${s.x}" y="${s.y}" width="${s.w}" height="${s.h}" rx="14" fill="${tint[i%4]}" stroke="${edge[i%4]}" stroke-dasharray="6 4"/><text x="${s.x+14}" y="${s.bottomLabel?s.y+s.h-12:s.y+24}" fill="${edge[i%4]}" font-size="15" font-weight="700">${esc(s.name)}</text>`));
if(m.separator){const S=m.separator,c=m.cloud,cx=c.x+c.w/2,cy=c.y+c.h/2;
 o.push(`<line x1="${S.x1}" y1="${S.y}" x2="${S.x2}" y2="${S.y}" stroke="#33506e" stroke-width="2" stroke-dasharray="14 8"/>`);
 arr(m.dci).forEach(l=>o.push(`<line x1="${l.x1}" y1="${l.y1}" x2="${l.x2}" y2="${l.y2}" stroke="#0a2540" stroke-width="3"/>`));
 const b=[[.18,.62,.2],[.36,.38,.26],[.6,.34,.3],[.8,.58,.22],[.5,.68,.26]].map(([fx,fy,fr])=>`<ellipse cx="${c.x+c.w*fx}" cy="${c.y+c.h*fy}" rx="${c.w*fr}" ry="${c.h*fr*1.5}"/>`).join('');
 o.push(`<g fill="#ffffff" stroke="#0a2540" stroke-width="2">${b}</g><g fill="#ffffff">${b}</g><text x="${cx}" y="${cy+6}" text-anchor="middle" fill="#0a2540" font-size="16" font-weight="700">${esc(c.label)}</text><text x="${cx}" y="${cy+24}" text-anchor="middle" fill="#33506e" font-size="11.5">${esc(c.sub)}</text>`)}
arr(m.links).forEach(l=>{const mx=(l.x1+l.x2)/2;o.push(`<line x1="${l.x1}" y1="${l.y1}" x2="${l.x2}" y2="${l.y2}" stroke="#0a2540" stroke-width="5" stroke-dasharray="2 8" stroke-linecap="round"/><text x="${mx}" y="${l.y1-14}" text-anchor="middle" fill="#0a2540" font-size="12">Inter-site link</text><text x="${mx}" y="${l.y1+28}" text-anchor="middle" fill="#4b6178" font-size="11">not seen by vCenter</text>`)});
arr(m.switches).forEach(s=>{
 o.push(`<rect x="${s.x}" y="${s.y}" width="${s.w}" height="${s.h}" rx="8" fill="${esc(s.fill||'#0a2540')}" stroke="${esc(s.fill||'#0a2540')}"/><text x="${s.x+14}" y="${s.ty}" fill="${esc(s.tc||'#fff')}" font-size="15" font-weight="700">${esc(s.name)}</text><text x="${s.x+14}" y="${s.ty+18}" fill="${s.tc==='#0a2540'?'#33506e':'#dbe9f6'}" font-size="12">${esc(s.info)}</text>`);
 arr(s.ports).forEach(p=>o.push(`<g><title>${esc(p.tip)}</title><rect x="${p.x-9}" y="${p.my}" width="18" height="14" fill="${esc(p.fill||'#8fd3ff')}" stroke="#fff"/><text transform="translate(${p.x+4} ${p.ly}) rotate(-90)" text-anchor="${p.la}" fill="${s.tc==='#0a2540'?'#0a2540':'#e8f2fb'}" font-size="11.5">${esc(p.label)}</text></g>`));
});
arr(m.hosts).forEach(h=>{
 o.push(`<g><title>${esc(h.full)}${h.fd?'\nvSAN fault domain: '+esc(h.fd):''}</title><rect x="${h.x}" y="${h.y}" width="${h.w}" height="${h.h}" rx="10" fill="#ffffff" stroke="#0a2540" stroke-width="1.5"/>${h.count>1?`<rect x="${h.x+6}" y="${h.y-6}" width="${h.w}" height="${h.h}" rx="10" fill="none" stroke="#0a2540" stroke-opacity=".35"/><rect x="${h.x+12}" y="${h.y-12}" width="${h.w}" height="${h.h}" rx="10" fill="none" stroke="#0a2540" stroke-opacity=".2"/>`:''}<text x="${h.x+14}" y="${h.y+24}" fill="#0a2540" font-size="16" font-weight="700">${esc(h.name)}${h.count>1?` <tspan fill="#4b6178" font-size="12" font-weight="400">${esc(arr(h.members).length>2?arr(h.members)[0]+' … '+arr(h.members).slice(-1):arr(h.members).join(', '))}</tspan>`:''}${arr(h.cards).length?` <tspan fill="#4b6178" font-size="11" font-weight="400">${arr(h.cards).map(c=>esc(c.id)+' '+esc(String(c.key).replace(/^0000:/,''))+' '+esc(c.driver)).join(' · ')}</tspan>`:''}${h.fd?` <tspan fill="#4b6178" font-size="12" font-weight="400">FD ${esc(h.fd)}</tspan>`:''}</text></g>`);
 if(h.vendor){const t=h.vendor.n+(h.model?' · '+h.model:''),pw=16+t.length*6.6,px=h.x+h.w-pw-16;o.push(`<g><title>${esc(h.full)}</title><rect x="${px}" y="${h.y-11}" width="${pw}" height="22" rx="11" fill="${esc(h.vendor.c)}" stroke="#ffffff" stroke-width="1.5"/><text x="${px+pw/2}" y="${h.y+4}" text-anchor="middle" fill="${esc(h.vendor.tc)}" font-size="11.5" font-weight="700">${esc(t)}</text></g>`)}
 arr(h.groups).forEach(g=>{
  o.push(`<rect x="${g.x}" y="${g.y}" width="${g.w}" height="${g.h}" rx="6" fill="${g.type==='VDS'?'#e3eef9':'#eef0f2'}" stroke="#9fb6cc"/><text x="${g.x+8}" y="${g.ly}" fill="#33506e" font-size="11.5" font-weight="600">${esc(g.label)}${g.type==='VDS'?' · VDS · MTU '+esc(g.mtu):''}</text>`);
  arr(g.nics).forEach(n=>o.push(`<g><title>${esc(n.nic)} · ${esc(n.ul||g.type)} · ${sp(n.spd)} · ${n.up?'up':'down'}${n.pci?'\nCard '+esc(n.cardId)+' · PCI '+esc(n.pci)+' · '+esc(n.driver):''}${n.nb?'\n'+esc(n.nb)+' '+esc(n.port):'\nno CDP/LLDP neighbor'}</title><rect x="${n.x}" y="${n.y}" width="${n.w}" height="${n.h}" rx="5" fill="${esc(n.fill)}" stroke="${n.up?'#0a2540':'#ff5c8a'}" stroke-width="${n.up?1:2}" ${n.usb?'stroke-dasharray="4 3"':''}/><text x="${n.cx}" y="${n.y+16}" text-anchor="middle" fill="#0a2540" font-size="13" font-weight="700">${esc(n.nic)}</text><text x="${n.cx}" y="${n.y+31}" text-anchor="middle" fill="#0a2540" font-size="11">${n.usb?'USB · ':''}${esc(n.ul||g.type)} · ${n.up?sp(n.spd):'DOWN'}</text>${n.cardId?`<rect x="${n.x+n.w-22}" y="${n.y-7}" width="24" height="15" rx="7" fill="${cardCol(n.cardId)}"/><text x="${n.x+n.w-10}" y="${n.y+4}" text-anchor="middle" fill="#fff" font-size="10" font-weight="700">${esc(n.cardId)}</text>`:''}</g>${n.up&&!n.nb&&g.type!=='vSS'?`<text x="${n.cx}" y="${n.ey===n.y?n.y-8:n.ey+16}" text-anchor="middle" fill="#ff5c8a" font-size="11">no neighbor</text>`:''}`));
  arr(g.vmks).forEach(v=>{const cats=arr(v.cats),k=cats[0],c=col(k),unk=cats.includes('unk');
   const dots=arr(v.dots).map(d=>d.st==='a'?`<circle cx="${d.x}" cy="${d.y}" r="4.5" fill="${c}"/>`:d.st==='s'?`<circle cx="${d.x}" cy="${d.y}" r="4" fill="none" stroke="${c}" stroke-width="1.6"/>`:`<circle cx="${d.x}" cy="${d.y}" r="4" fill="none" stroke="${c}" stroke-dasharray="1.5 1.5"/>`).join('');
   o.push(`<g data-s="${esc(cats.join(' '))}"><title>${esc(v.tip)}</title><rect x="${v.x}" y="${v.y}" width="${v.w}" height="${v.h}" rx="5" fill="#ffffff" stroke="${unk?'#ff5c8a':'#b8c7d6'}" stroke-width="${unk?2:1}"/><rect x="${v.x}" y="${v.y}" width="5" height="${v.h}" rx="2" fill="${c}"/><text x="${v.x+10}" y="${v.y+15}" fill="#0a2540" font-size="13" font-weight="700">${esc(v.vmk)} <tspan fill="${c}">${esc(v.label)}</tspan></text><text x="${v.x+10}" y="${v.y+29}" fill="#4b6178" font-size="11">${esc(v.line2)}</text>${dots}</g>`)});
 });
});
arr(m.cables).forEach(c=>{const my=(c.y1+c.y2)/2,d=c.st==='s'?`stroke-dasharray="${Math.max(9,c.w*3.5)} ${Math.max(6,c.w*2.2)}"`:c.st==='i'?'stroke-dasharray="1 4" stroke-linecap="round"':'';
 o.push(`<path data-s="${esc(c.k)}" d="M${c.x1},${c.y1} C${c.x1},${my} ${c.x2},${my} ${c.x2},${c.y2}" fill="none" stroke="${esc(c.c)}" stroke-width="${c.w}" ${d}${c.down?' stroke-opacity=".35"':''}><title>${esc(c.tip)}</title></path>`)});
if(!arr(m.hosts).length)o.push(`<text x="${m.W/2}" y="${m.H/2}" text-anchor="middle" fill="#4b6178" font-size="20">No host selected</text>`);
o.push(`<a href="mailto:valentin@vcollin.com"><text x="${m.W-16}" y="${m.H-12}" text-anchor="end" font-size="12.5" font-weight="600" fill="#6f8aa6">Made by valentin@vcollin.com · © ${M.year} Valentin Collin</text></a>`);svg.innerHTML=o.join('');
applyFocus();pz.load(m.W,m.H)}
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
// Host picker: re-pack the chosen hosts of the full layout (every host drawn)
function layout(B,sel){
 const m=JSON.parse(JSON.stringify(B)),HG=36,SG=170,mir=!!m.separator,nic={};
 const hs=arr(m.hosts).filter(h=>sel.has(h.name));let x=40,prev=null;
 hs.forEach(h=>{if(prev!==null&&h.site!==prev)x=mir?40:x+SG-HG;prev=h.site;const dx=x-h.x;h.x+=dx;
  arr(h.groups).forEach(g=>{g.x+=dx;arr(g.nics).forEach(n=>{n.x+=dx;n.cx+=dx;n.px=null;nic[n.id]=n});arr(g.vmks).forEach(v=>{v.x+=dx;arr(v.dots).forEach(d=>d.x+=dx)})});x+=h.w+HG});
 const sws=[],sts=[];
 arr(m.sites).forEach(st=>{const sh=hs.filter(h=>h.site===st.key);if(!sh.length)return;
  let x0=Math.min(...sh.map(h=>h.x)),x1=Math.max(...sh.map(h=>h.x+h.w));const span=x1-x0,ss=arr(m.switches).filter(w=>w.site===st.key);
  if(ss.length){const sw=Math.max(240,Math.min(700,(span-40*(ss.length-1))/ss.length)),tot=sw*ss.length+40*(ss.length-1);let sx=x0+(span-tot)/2;
   ss.forEach(w=>{const ps=arr(w.ports).filter(p=>nic[p.ni]).sort((a,b)=>nic[a.ni].cx-nic[b.ni].cx),step=sw/Math.max(1,ps.length);
    ps.forEach((p,k)=>{p.x=Math.round((sx+step*k+step/2)*10)/10;nic[p.ni].px=p.x});
    w.ports=ps;w.x=Math.round(sx*10)/10;w.w=Math.round(sw*10)/10;sws.push(w);sx+=sw+40;x1=Math.max(x1,sx-40);x0=Math.min(x0,sx-40-sw)})}
  st.x=x0-22;st.w=x1-x0+44;sts.push(st)});
 m.cables=arr(m.cables).filter(c=>nic[c.ni]&&nic[c.ni].px!=null).map(c=>{const n=nic[c.ni];c.x1=n.px+c.o;c.x2=n.cx+c.o;return c});
 m.W=Math.ceil(Math.max(560,...hs.map(h=>h.x+h.w),...sws.map(w=>w.x+w.w))+40);
 m.hosts=hs;m.switches=sws;m.sites=sts;m.links=[];m.dci=[];
 if(mir){const c=m.cloud;c.x=Math.round(m.W/2-150);m.separator.x2=m.W-10;
  sws.forEach(w=>m.dci.push(w.flip?{x1:w.x+w.w/2,y1:w.y+w.h,x2:c.x+c.w/2,y2:c.y+18}:{x1:w.x+w.w/2,y1:w.y,x2:c.x+c.w/2,y2:c.y+c.h-18}))}
 else for(let i=0;i<sts.length-1;i++){const a=sws.filter(w=>w.site===sts[i].key).pop(),b=sws.find(w=>w.site===sts[i+1].key);if(a&&b)m.links.push({x1:a.x+a.w,y1:a.y+40,x2:b.x,y2:a.y+40})}
 return m}
const B=M.full||M,all=arr(B.hosts).map(h=>h.name),hp=document.getElementById('hp');
const bySite=arr(B.sites).map(s=>({name:s.name,hosts:arr(B.hosts).filter(h=>h.site===s.key).map(h=>h.name)})).filter(s=>s.hosts.length);
let view=M.full?'std':'all',sel=new Set(all);
hp.innerHTML=`<b>Hosts</b>${M.full?`<span class="seg"><button data-v="std" title="Identical hosts drawn once">Standard nodes</button><button data-v="all">Every host</button></span>`:''}<label>Show the first <input id="hn" type="number" min="1" max="${Math.max(...bySite.map(s=>s.hosts.length))}" placeholder="all"> per site</label><button data-a="all">All</button><button data-a="none">None</button><details><summary id="hsum"></summary><div class="hl">${bySite.map(s=>`<fieldset><legend>${esc(s.name)}</legend>${s.hosts.map(n=>`<label><input type="checkbox" value="${esc(n)}">${esc(n)}</label>`).join('')}</fieldset>`).join('')}</div></details>`;
function render(){
 hp.querySelectorAll('[data-v]').forEach(b=>b.setAttribute('aria-pressed',b.dataset.v===view));
 hp.querySelectorAll('input[type=checkbox]').forEach(c=>c.checked=sel.has(c.value));
 document.getElementById('hsum').textContent=`Choose hosts (${view==='std'?all.length:sel.size} / ${all.length})`;
 draw(view==='std'||sel.size===all.length&&!M.full?M:layout(B,sel));
 document.getElementById('cab').innerHTML=arr(M.cabling).filter(r=>view==='std'||sel.has(r.h)).map(r=>`<tr>${Object.values(r).map(c=>`<td>${esc(c)}</td>`).join('')}</tr>`).join('')}
hp.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;
 if(b.dataset.v){view=b.dataset.v;if(view==='all'&&!sel.size)sel=new Set(all)}
 else{sel=new Set(b.dataset.a==='all'?all:[]);view='all';hp.querySelector('#hn').value=''}
 render()});
hp.addEventListener('change',e=>{const t=e.target;
 if(t.id==='hn'){const n=parseInt(t.value,10);sel=new Set(n>0?bySite.flatMap(s=>s.hosts.slice(0,n)):all)}
 else if(t.type==='checkbox'){if(view==='std')sel=new Set(all);t.checked?sel.add(t.value):sel.delete(t.value);hp.querySelector('#hn').value=''}
 else return;
 view='all';render()});
let focus=null;const bar=document.getElementById('bar');
function applyFocus(){svg.querySelectorAll('[data-s]').forEach(el=>{el.style.opacity=!focus||el.dataset.s.split(' ').includes(focus)?1:.1})}
bar.innerHTML=Object.keys(L).filter(k=>k!=='local').map(k=>`<button data-k="${esc(k)}" aria-pressed="false"><i style="background:${esc(L[k].c)}"></i>${esc(L[k].l)}</button>`).join('');
bar.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;focus=focus===b.dataset.k?null:b.dataset.k;
 bar.querySelectorAll('button').forEach(x=>x.setAttribute('aria-pressed',x.dataset.k===focus));applyFocus()});
document.getElementById('key').innerHTML='<span><svg width="44" height="10" aria-hidden="true"><line x1="2" y1="5" x2="42" y2="5" stroke="#0a2540" stroke-width="3"/></svg> active uplink</span><span><svg width="44" height="10" aria-hidden="true"><line x1="2" y1="5" x2="42" y2="5" stroke="#0a2540" stroke-width="3" stroke-dasharray="10.5 6.6"/></svg> passive (standby) uplink</span><span><svg width="44" height="10" aria-hidden="true"><line x1="2" y1="5" x2="42" y2="5" stroke="#0a2540" stroke-width="3" stroke-dasharray="1 4" stroke-linecap="round"/></svg> inferred (NSX TEP, vSS)</span><span>line color = traffic · width = speed · dot = uplink used by the VMkernel adapter (ring = standby)</span>'+Object.values(M.speeds||{}).map(s=>`<span><s style="background:${esc(s.c)}"></s>${esc(s.l)}</span>`).join('')+'<span><b style="background:#0a2540;color:#fff;border-radius:7px;padding:0 6px;font-size:11px;margin-right:6px">C1</b>physical card (PCI address)</span><span><s style="background:#fff;border-style:dashed"></s>USB NIC</span><span><s style="background:#e5e7eb;border:2px solid #ff5c8a"></s>Link down</span>';

document.getElementById('finds').innerHTML=arr(M.findings).map(f=>`<div class="f ${esc(f.level)}"><b>${esc(f.title)}</b>${esc(f.text)}</div>`).join('');
render();
}
</script></body></html>
'@

#endregion

#region --- Input ---

$InputPath = $InputPath.TrimEnd('\', '/')
if (Test-Path -Path $InputPath -PathType Container) {
    $latest = Get-ChildItem -Path $InputPath -Filter "*-Uplinks.csv" -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latest) {
        Write-Log "No *-Uplinks.csv file in $InputPath." "ERROR"
        exit 1
    }
    $prefixPath = $latest.FullName -replace '-Uplinks\.csv$', ''
} else {
    $prefixPath = $InputPath -replace '-(Uplinks|VMkernel|PortGroups)\.csv$', ''
}
$uplinkCsv = "$prefixPath-Uplinks.csv"
$vmkCsv    = "$prefixPath-VMkernel.csv"
foreach ($f in @($uplinkCsv, $vmkCsv)) {
    if (-not (Test-Path -Path $f -PathType Leaf)) {
        Write-Log "Report not found: $f" "ERROR"
        exit 1
    }
}
if (-not $OutputFolder) { $OutputFolder = Split-Path -Path (Resolve-Path $uplinkCsv) -Parent }
if (-not $FilePrefix)   { $FilePrefix = Split-Path -Path $prefixPath -Leaf }
if (-not (Test-Path -Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }

$allUplinks = Import-DelimitedFile $uplinkCsv
$allVmks    = Import-DelimitedFile $vmkCsv
Write-Log "Read $($allUplinks.Count) vmnic(s) and $($allVmks.Count) VMkernel adapter(s) from $prefixPath-*.csv"
if ($allUplinks.Count -gt 0 -and -not ($allUplinks[0].PSObject.Properties.Name -contains 'VsanFaultDomain')) {
    Write-Log "No VsanFaultDomain column (reports from Get-VdsNetworkMap before 1.1.0): sites come from -SiteMap, -SiteRegex or the switch names." "INFO"
}

$script:siteRows = @()
if ($SiteMap) {
    if (-not (Test-Path -Path $SiteMap -PathType Leaf)) {
        Write-Log "Site map not found: $SiteMap" "ERROR"
        exit 1
    }
    $script:siteRows = @(Import-DelimitedFile $SiteMap | Where-Object { $_.Name -and $_.Site })
    Write-Log "$($script:siteRows.Count) site mapping rule(s) loaded from $SiteMap"
}

$clusters = @($allUplinks | ForEach-Object { $_.Cluster } | Sort-Object -Unique)
if ($ClusterName) {
    $clusters = @($clusters | Where-Object { $c = $_; @($ClusterName | Where-Object { $c -like $_ }).Count -gt 0 })
}
if ($clusters.Count -eq 0) {
    Write-Log "No cluster to draw (check -ClusterName)." "WARN"
    exit 0
}

#endregion

#region --- Layout constants ---

$COL = 112   # width of one vmnic column
$PAD = 14    # host inner padding
$GG  = 12    # gap between switch groups in a host
$HG  = 36    # gap between hosts
$SG  = 170   # extra gap between sites
$SWY = 70    # top of the switch row
$SWH = 150   # switch height
$Y0  = 400   # top of the host row
$ROW = 58    # VMkernel row height

#endregion

$written = [System.Collections.Generic.List[string]]::new()

# Layout with every host drawn (no standard node), for the host picker of the HTML page
$fullModels = @{}
if (-not $ModelOnly -and $MaxHostsPerSite -gt 0 -and $Format -contains 'Html') {
    $selfArgs = @{}
    foreach ($k in $PSBoundParameters.Keys) { $selfArgs[$k] = $PSBoundParameters[$k] }
    foreach ($k in @('PassThru', 'Format', 'OutputFolder', 'FilePrefix')) { [void]$selfArgs.Remove($k) }
    $selfArgs['InputPath'] = $InputPath
    $selfArgs['MaxHostsPerSite'] = 0
    $selfArgs['ModelOnly'] = $true
    foreach ($r in @(& $PSCommandPath @selfArgs)) { if ($r.Cluster) { $fullModels[$r.Cluster] = $r.Model } }
}

foreach ($cluster in $clusters) {
    Write-Log "Building the LLD of cluster $cluster"
    $clUplinks = @($allUplinks | Where-Object { $_.Cluster -eq $cluster })
    $clVmks = @($allVmks    | Where-Object { $_.Cluster -eq $cluster })
    $findings = [System.Collections.Generic.List[object]]::new()

    #region --- Sites ---
    $switchNames = @($clUplinks | Where-Object { $_.NeighborSwitch } | ForEach-Object { Get-SwitchName $_.NeighborSwitch } | Sort-Object -Unique)
    $switchSite = @{}
    $switchSrc = @{}
    $autoSite = if ($NoSiteAutoDetect) { @{} } else { Get-AutoSwitchSite $clUplinks $switchNames }
    foreach ($sn in $switchNames) {
        $site = Get-MappedSite @($sn); $src = "site map"
        if (-not $site -and $SiteRegex) {
            $m = [regex]::Match($sn, $SiteRegex)
            if ($m.Success) { $site = if ($m.Groups.Count -gt 1) { $m.Groups[1].Value } else { $m.Value } }
            $src = "switch name regex"
        }
        if (-not $site -and $autoSite.ContainsKey($sn)) { $site = $autoSite[$sn]; $src = "switch names, automatic" }
        $switchSite[$sn] = $site
        $switchSrc[$sn] = $src
    }
    $hostNames = @($clUplinks | ForEach-Object { $_.VMHost } | Sort-Object -Unique)
    $hostSite = @{}
    $siteSource = @{}
    foreach ($hn in $hostNames) {
        $short = ($hn -split '\.')[0]
        $hu = @($clUplinks | Where-Object { $_.VMHost -eq $hn })
        $site = Get-MappedSite @($hn, $short); $src = "site map"
        if (-not $site) { $site = Get-Majority @($hu | ForEach-Object { $_.VsanFaultDomain }); $src = "vSAN fault domain" }
        if (-not $site) {
            $hsw = @($hu | Where-Object { $_.NeighborSwitch } | ForEach-Object { Get-SwitchName $_.NeighborSwitch })
            $site = Get-Majority @($hsw | ForEach-Object { $switchSite[$_] })
            $src = Get-Majority @($hsw | ForEach-Object { $switchSrc[$_] })
        }
        if (-not $site) { $site = ""; $src = "" }
        $hostSite[$hn] = $site
        if ($src) { $siteSource[$src] = $true }
    }
    foreach ($sn in $switchNames) {
        if (-not $switchSite[$sn]) {
            $switchSite[$sn] = Get-Majority @($clUplinks | Where-Object { $_.NeighborSwitch -and (Get-SwitchName $_.NeighborSwitch) -eq $sn } | ForEach-Object { $hostSite[$_.VMHost] })
        }
    }
    $siteOrder = @($hostNames | ForEach-Object { $hostSite[$_] } | Select-Object -Unique)
    # Location name from the switch names, shown next to a site named after a fault domain
    $siteTag = @{}
    foreach ($s in $siteOrder) {
        $tag = Get-Majority @($clUplinks | Where-Object { $hostSite[$_.VMHost] -eq $s -and $_.NeighborSwitch } | ForEach-Object { $autoSite[(Get-SwitchName $_.NeighborSwitch)] })
        if ($tag -and $tag -ne $s -and $tag -notmatch '^Site \d+$') { $siteTag[$s] = $tag }
    }
    # A switch is drawn in a site of its hosts: if its own site is not one of them
    # (e.g. hosts placed by vSAN fault domain), use the site of most of its hosts
    foreach ($sn in $switchNames) {
        if ($siteOrder -notcontains $switchSite[$sn]) {
            $switchSite[$sn] = Get-Majority @($clUplinks | Where-Object { $_.NeighborSwitch -and (Get-SwitchName $_.NeighborSwitch) -eq $sn } | ForEach-Object { $hostSite[$_.VMHost] })
        }
    }
    #endregion

    #region --- Hosts, groups, vmnics, VMkernel rows ---
    $hosts = [System.Collections.Generic.List[object]]::new()
    $nicsAll = [System.Collections.Generic.List[object]]::new()
    $sortedHosts = @($hostNames | Sort-Object @{ Expression = { [array]::IndexOf($siteOrder, $hostSite[$_]) } }, @{ Expression = { $_ } })
    $maxRows = (@($clVmks | Group-Object VMHost, Switch | ForEach-Object { $_.Count }) + 1 | Measure-Object -Maximum).Maximum
    $HH = 118 + $maxRows * $ROW

    # Rows per site. Two sites: mirrored layout, first site on top (hosts, then switches),
    # second site below (switches, then hosts), switches face to face around the inter-site cloud.
    $mirror = ($siteOrder.Count -eq 2)
    $rowOf = @{}
    $cloud = $null
    if ($mirror) {
        $hyA = 60
        $syA = $hyA + $HH + 170
        $cloudY = $syA + $SWH + 50
        $syB = $cloudY + 110 + 50
        $hyB = $syB + $SWH + 170
        $rowOf[$siteOrder[0]] = @{ hy = $hyA; sy = $syA; flip = $true }
        $rowOf[$siteOrder[1]] = @{ hy = $hyB; sy = $syB; flip = $false }
        $diagH = $hyB + $HH + 104
    } else {
        foreach ($s in $siteOrder) { $rowOf[$s] = @{ hy = $Y0; sy = $SWY; flip = $false } }
        $diagH = $Y0 + $HH + 74
    }

    # Readability rule: up to -MaxHostsPerSite hosts drawn per site. Above that, hosts with the
    # same network configuration are drawn once, as a "standard node" card with a host count.
    $drawList = [System.Collections.Generic.List[object]]::new()
    $variantWarn = @()
    foreach ($s in $siteOrder) {
        $sh = @($sortedHosts | Where-Object { $hostSite[$_] -eq $s })
        if ($MaxHostsPerSite -eq 0 -or $sh.Count -le $MaxHostsPerSite) {
            foreach ($hn in $sh) { $drawList.Add(@{ Rep = $hn; Members = @($hn) }) }
            continue
        }
        $bySig = [ordered]@{}
        foreach ($hn in $sh) {
            $sig = Get-HostSignature @($clUplinks | Where-Object { $_.VMHost -eq $hn }) @($clVmks | Where-Object { $_.VMHost -eq $hn })
            if (-not $bySig.Contains($sig)) { $bySig[$sig] = [System.Collections.Generic.List[string]]::new() }
            $bySig[$sig].Add($hn)
        }
        foreach ($k in $bySig.Keys) { $drawList.Add(@{ Rep = $bySig[$k][0]; Members = $bySig[$k].ToArray() }) }
        if ($bySig.Count -gt $MaxHostsPerSite) { $variantWarn += "$(if ($s) { $s } else { 'cluster' }): $($bySig.Count) configurations" }
    }

    $x = 40
    $prevSite = $null
    foreach ($entry in $drawList) {
        $hn = $entry.Rep
        $members = @($entry.Members | ForEach-Object { ($_ -split '\.')[0] })
        if ($null -ne $prevSite -and $hostSite[$hn] -ne $prevSite) { if ($mirror) { $x = 40 } else { $x += $SG - $HG } }
        $prevSite = $hostSite[$hn]
        $hy = $rowOf[$hostSite[$hn]].hy
        $flip = $rowOf[$hostSite[$hn]].flip
        $nicY = if ($flip) { $hy + $HH - 52 } else { $hy + 44 }
        $hu = @($clUplinks | Where-Object { $_.VMHost -eq $hn })
        $hv = @($clVmks | Where-Object { $_.VMHost -eq $hn })
        # Cards of the host, numbered C1, C2... in PCI order
        $cardKeys = @($hu | ForEach-Object { Get-CardKey $_.PciSlot } | Where-Object { $_ } | Sort-Object -Unique)
        $cards = @(for ($ci = 0; $ci -lt $cardKeys.Count; $ci++) {
            $ports = @($hu | Where-Object { (Get-CardKey $_.PciSlot) -eq $cardKeys[$ci] })
            [ordered]@{ id = "C$($ci + 1)"; key = $cardKeys[$ci]; driver = (Get-Majority @($ports | ForEach-Object { $_.Driver })); ports = @($ports | ForEach-Object { $_.Vmnic }) }
        })
        $typeRank = @{ VDS = 0; vSS = 1; Unused = 2 }
        $swList = @($hu | Group-Object { if ($_.SwitchType -eq 'Unused') { '(unused)' } else { $_.Switch } } |
            ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Type = $_.Group[0].SwitchType } } |
            Sort-Object @{ Expression = { $typeRank["$($_.Type)"] } }, Name)
        $groups = [System.Collections.Generic.List[object]]::new()
        $gx = $x + $PAD
        foreach ($sw in $swList) {
            $gNics = @($hu | Where-Object { $(if ($_.SwitchType -eq 'Unused') { '(unused)' } else { $_.Switch }) -eq $sw.Name } |
                Sort-Object @{ Expression = { if ($_.Uplink) { $_.Uplink } else { $_.Vmnic } } }, Vmnic)
            $gVmks = @($hv | Where-Object { $sw.Type -ne 'Unused' -and $_.Switch -eq $sw.Name } |
                Sort-Object @{ Expression = { [int]($_.Vmk -replace '\D', '') } })
            $isBmc = @($gNics | Where-Object { $_.Vmnic -notlike 'vusb*' }).Count -eq 0
            $nicObjs = [System.Collections.Generic.List[object]]::new()
            $j = 0
            foreach ($n in $gNics) {
                $speed = 0; [void][int]::TryParse("$($n.SpeedMb)", [ref]$speed)
                $nicObjs.Add([ordered]@{
                    host = ($hn -split '\.')[0]; hostFull = $hn; nic = $n.Vmnic; ul = $n.Uplink; spd = $speed
                    up = ("$($n.LinkUp)" -eq 'True'); sw = $sw.Name; swType = $sw.Type; mtu = "$($n.SwitchMtu)"
                    nb = $(if ($n.NeighborSwitch) { Get-SwitchName $n.NeighborSwitch } else { "" })
                    port = "$($n.NeighborPort)"; src = "$($n.NeighborSource)"; mgmt = "$($n.NeighborMgmtAddress)"
                    plat = "$($n.CdpPlatform)"; nbMtu = "$($n.CdpMtu)"; swDesc = "$($n.CdpSoftwareVersion) $($n.LldpSystemDescription)"
                    fill = (Get-SpeedClass $speed ("$($n.LinkUp)" -eq 'True')).Color; usb = ($n.Vmnic -like 'vusb*')
                    pci = "$($n.PciSlot)"; driver = "$($n.Driver)"; cardId = $(if ($n.PciSlot) { "C$([array]::IndexOf($cardKeys, (Get-CardKey $n.PciSlot)) + 1)" } else { "" })
                    memberPorts = @($entry.Members | Where-Object { $_ -ne $hn } | ForEach-Object { $m = $_; $clUplinks | Where-Object { $_.VMHost -eq $m -and $_.Vmnic -eq $n.Vmnic } | ForEach-Object { "$(($m -split '\.')[0]): $(Get-SwitchName $_.NeighborSwitch) $($_.NeighborPort)" } })
                    x = $gx + $j * $COL + 5; y = $nicY; w = $COL - 10; h = 38; ey = $(if ($flip) { $nicY + 38 } else { $nicY }); cx = $gx + $j * $COL + $COL / 2
                    traffic = [ordered]@{}
                })
                $j++
            }
            $vmkObjs = [System.Collections.Generic.List[object]]::new()
            $r = 0
            foreach ($v in $gVmks) {
                $cats = Get-VmkCategory $v $isBmc
                $act = @("$($v.ActiveUplinks)" -split ',' | Where-Object { $_ })
                $stb = @("$($v.StandbyUplinks)" -split ',' | Where-Object { $_ })
                $inferred = ($act.Count -eq 0 -and $stb.Count -eq 0 -and $cats[0] -notin @('local'))
                $dots = [System.Collections.Generic.List[object]]::new()
                $ry = if ($flip) { $hy + 60 + $r * $ROW } else { $hy + 110 + $r * $ROW }
                foreach ($n in $nicObjs) {
                    $st = if ($act -contains $n.ul) { 'a' } elseif ($stb -contains $n.ul) { 's' } elseif ($inferred) { 'i' } else { '' }
                    if (-not $st) { continue }
                    $dots.Add([ordered]@{ x = $n.cx; y = $ry + 44; st = $st })
                    foreach ($c in $cats) {
                        if ($c -eq 'local') { continue }
                        $cur = $n.traffic[$c]
                        if (-not $cur -or $st -eq 'a' -or ($st -eq 's' -and $cur -eq 'i')) { $n.traffic[$c] = $st }
                    }
                }
                $sub = if ($cats -contains 'tep') { 'NSX' } elseif ($v.Vlan -and $v.Vlan -ne 'None') { $v.Vlan } else { '' }
                $vmkObjs.Add([ordered]@{
                    vmk = $v.Vmk; cats = $cats; mtu = "$($v.Mtu)"; label = (($cats | ForEach-Object { $Categories[$_].Label }) -join ' + ')
                    line2 = (@($v.IPv4, $sub, $v.Mtu) | Where-Object { $_ }) -join ' · '
                    x = $gx + 5; y = $ry; w = $gNics.Count * $COL - 10; h = $ROW - 6
                    tip = "$($v.Vmk) · services: $(if ($v.Services) { $v.Services } else { 'none' }) · stack $($v.TcpIpStack)`n$($v.PortGroup)`n$($v.Vlan) · $($v.IPv4)$(if ("$($v.Dhcp)" -eq 'True') { ' (DHCP)' }) / $($v.SubnetMask) · gw $($v.Gateway) · MTU $($v.Mtu)`nActive: $(if ($act) { $act -join ', ' } else { '-' }) · Standby: $(if ($stb) { $stb -join ', ' } else { '-' })$(if ($inferred) { ' (path inferred)' })"
                    dots = $dots.ToArray()
                })
                $r++
            }
            $gw = [math]::Max(1, $gNics.Count) * $COL
            $groups.Add([ordered]@{
                name = $sw.Name; label = ($sw.Name -replace "^$([regex]::Escape($cluster))-", ''); type = $sw.Type
                mtu = $(if ($gNics.Count) { "$($gNics[0].SwitchMtu)" } else { "" })
                x = $gx; y = $hy + 36; w = $gw; h = $HH - 46; ly = $(if ($flip) { $hy + 52 } else { $hy + 100 }); nics = $nicObjs.ToArray(); vmks = $vmkObjs.ToArray()
            })
            foreach ($n in $nicObjs) { $n['id'] = $nicsAll.Count; $nicsAll.Add($n) }
            $gx += $gw + $GG
        }
        $hw = ($gx - $GG + $PAD) - $x
        $fd = Get-Majority @($hu | ForEach-Object { $_.VsanFaultDomain })
        $hName = if ($members.Count -gt 1) { "Standard node x$($members.Count)" } else { ($hn -split '\.')[0] }
        $hFull = if ($members.Count -gt 1) { "$($members.Count) hosts with the same network configuration (drawn: $(($hn -split '\.')[0])):`n$($members -join ', ')" } else { $hn }
        foreach ($g in $groups) { foreach ($n in $g.nics) { $n.card = $(if ($members.Count -gt 1) { "$hName ($($members -join ', '))" } else { $n.host }) } }
        $hw0 = $hu | Select-Object -First 1
        $hVendor = Get-Vendor "$($hw0.HostVendor) $($hw0.HostModel)" 'Server'
        $hwText = (@("$($hw0.HostVendor)".Trim(), "$($hw0.HostModel)".Trim(), $(if ($hw0.EsxiVersion) { "ESXi $($hw0.EsxiVersion)" })) | Where-Object { $_ }) -join ' · '
        if ($hwText) { $hFull += "`n$hwText" }
        $hosts.Add([ordered]@{ vendor = $hVendor; model = ("$($hw0.HostModel)".Trim() -replace '^ProLiant\s+', ''); name = $hName; full = $hFull; count = $members.Count; members = $members; cards = $cards; site = $hostSite[$hn]; fd = $fd; x = $x; y = $hy; w = $hw; h = $HH; groups = $groups.ToArray() })
        $x += $hw + $HG
    }
    #endregion

    #region --- Switches and ports ---
    $switches = [System.Collections.Generic.List[object]]::new()
    $sites = [System.Collections.Generic.List[object]]::new()
    foreach ($s in $siteOrder) {
        $sh = @($hosts | Where-Object { $_.site -eq $s })
        $x0 = ($sh | ForEach-Object { $_.x } | Measure-Object -Minimum).Minimum
        $x1 = ($sh | ForEach-Object { $_.x + $_.w } | Measure-Object -Maximum).Maximum
        $siteRow = $rowOf[$s]
        $names = @($switchNames | Where-Object { $switchSite[$_] -eq $s })
        $span = $x1 - $x0
        if ($names.Count -gt 0) {
            $sw = [math]::Max(240, [math]::Min(700, ($span - 40 * ($names.Count - 1)) / $names.Count))
            $tot = $sw * $names.Count + 40 * ($names.Count - 1)
            $sx = $x0 + ($span - $tot) / 2
            foreach ($nm in $names) {
                $ex = $nicsAll | Where-Object { $_.nb -eq $nm } | Select-Object -First 1
                $swVendor = Get-Vendor "$($ex.plat) $($ex.swDesc)" 'Switch'
                $swModel = if ($ex.plat) { $ex.plat } else { Get-SwitchModel ("$($ex.swDesc)".Trim()) }
                $ports = @($nicsAll | Where-Object { $_.nb -eq $nm } | Sort-Object { $_.cx })
                $step = $sw / [math]::Max(1, $ports.Count)
                $pObjs = [System.Collections.Generic.List[object]]::new()
                # Port label: own port, "+N" when the card stands for N more hosts
                $k = 0
                foreach ($p in $ports) {
                    $px = [math]::Round($sx + $step * $k + $step / 2, 1)
                    if ($siteRow.flip) {
                        # Ports on the top edge, label reads downward from the port
                        $p.px = $px; $p.py = $siteRow.sy
                        $pObjs.Add([ordered]@{ ni = $p.id; label = "$(Get-ShortPort $p.port)$(if ($p.memberPorts.Count) { " +$($p.memberPorts.Count)" })"; full = $p.port; x = $px; y = $siteRow.sy; my = $siteRow.sy; ly = $siteRow.sy + 22; la = 'end'; fill = $p.fill; tip = "$nm $($p.port) <-> $($p.host) $($p.nic)$(if ($p.memberPorts.Count) { "`nSame vmnic on: $($p.memberPorts -join '; ')" })" })
                    } else {
                        $p.px = $px; $p.py = $siteRow.sy + $SWH
                        $pObjs.Add([ordered]@{ ni = $p.id; label = "$(Get-ShortPort $p.port)$(if ($p.memberPorts.Count) { " +$($p.memberPorts.Count)" })"; full = $p.port; x = $px; y = $siteRow.sy + $SWH; my = $siteRow.sy + $SWH - 14; ly = $siteRow.sy + $SWH - 20; la = 'start'; fill = $p.fill; tip = "$nm $($p.port) <-> $($p.host) $($p.nic)$(if ($p.memberPorts.Count) { "`nSame vmnic on: $($p.memberPorts -join '; ')" })" })
                    }
                    $k++
                }
                $switches.Add([ordered]@{
                    name = $nm; site = $s; x = [math]::Round($sx, 1); y = $siteRow.sy; w = [math]::Round($sw, 1); h = $SWH; flip = $siteRow.flip
                    ty = $(if ($siteRow.flip) { $siteRow.sy + $SWH - 30 } else { $siteRow.sy + 24 })
                    info = ((@($(if ($swVendor) { $swVendor.n }), $swModel, $ex.mgmt, $(if ($ex.nbMtu) { "MTU $($ex.nbMtu)" }), $ex.src) | Where-Object { $_ }) -join ' · ')
                    fill = $(if ($swVendor) { $swVendor.c } else { '#0a2540' }); tc = $(if ($swVendor) { $swVendor.tc } else { '#ffffff' })
                    ports = $pObjs.ToArray()
                })
                $sx += $sw + 40
                $x1 = [math]::Max($x1, $sx - 40); $x0 = [math]::Min($x0, $sx - 40 - $sw)
            }
        }
        $siteName = if ($s) { "Site $s$(if ($siteTag[$s]) { " ($($siteTag[$s]))" })" } elseif ($siteOrder.Count -eq 1) { "Site (not set)" } else { "No site" }
        if ($mirror -and $siteRow.flip) { $by = 22; $bh = $siteRow.sy + $SWH + 20 - 22 }
        elseif ($mirror)            { $by = $siteRow.sy - 20; $bh = $siteRow.hy + $HH + 40 - $by }
        else                        { $by = 22; $bh = $Y0 + $HH + 6 }
        $sites.Add([ordered]@{ key = "$s"; name = $siteName; x = $x0 - 22; y = $by; w = ($x1 - $x0) + 44; h = $bh; bottomLabel = ($mirror -and -not $siteRow.flip) })
    }
    $diagW = [math]::Ceiling((@($hosts | ForEach-Object { $_.x + $_.w }) + @($switches | ForEach-Object { $_.x + $_.w }) | Measure-Object -Maximum).Maximum + 40)

    # Inter-site: cloud + separator (two sites), or a dotted link between consecutive sites
    $links = [System.Collections.Generic.List[object]]::new()
    $dci = [System.Collections.Generic.List[object]]::new()
    $separator = $null
    if ($mirror) {
        $cloud = [ordered]@{ x = [math]::Round($diagW / 2 - 150, 1); y = $cloudY; w = 300; h = 110; label = 'Inter-site link'; sub = 'DCI / WAN, not seen by vCenter' }
        $separator = [ordered]@{ x1 = 10; x2 = $diagW - 10; y = $cloudY + 55 }
        foreach ($sw in $switches) {
            $sx2 = $sw.x + $sw.w / 2
            if ($sw.flip) { $dci.Add([ordered]@{ x1 = $sx2; y1 = $sw.y + $SWH; x2 = $cloud.x + $cloud.w / 2; y2 = $cloud.y + 18 }) }
            else          { $dci.Add([ordered]@{ x1 = $sx2; y1 = $sw.y; x2 = $cloud.x + $cloud.w / 2; y2 = $cloud.y + $cloud.h - 18 }) }
        }
    }
    for ($i = 0; -not $mirror -and $i -lt $siteOrder.Count - 1; $i++) {
        $a = $switches | Where-Object { $_.site -eq $siteOrder[$i] } | Select-Object -Last 1
        $b = $switches | Where-Object { $_.site -eq $siteOrder[$i + 1] } | Select-Object -First 1
        if ($a -and $b) { $links.Add([ordered]@{ x1 = $a.x + $a.w; y1 = $SWY + 40; x2 = $b.x; y2 = $SWY + 40 }) }
    }
    #endregion

    #region --- Cables ---
    $cables = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $nicsAll) {
        if (-not $n.nb -or $null -eq $n.px) { continue }
        $lw = Get-LineWidth $n.spd
        $keys = @($n.traffic.Keys)
        if ($keys.Count -eq 0) { $keys = @('none') }
        $gap = $lw + 2.2
        for ($i = 0; $i -lt $keys.Count; $i++) {
            $k = $keys[$i]
            $o = [math]::Round(($i - ($keys.Count - 1) / 2) * $gap, 2)
            $st = if ($k -eq 'none') { 'n' } else { $n.traffic[$k] }
            $stText = switch ($st) { 'a' { 'active' } 's' { 'standby' } 'i' { 'inferred' } default { 'no VMkernel' } }
            $cables.Add([ordered]@{
                ni = $n.id; k = $k; c = $Categories[$k].Color; w = $lw; st = $st; o = $o
                x1 = $n.px + $o; y1 = $n.py; x2 = $n.cx + $o; y2 = $n.ey; down = (-not $n.up)
                tip = "$($n.host) $($n.nic) ($(if ($n.ul) { $n.ul } else { $n.sw })) <-> $($n.nb) $($n.port)`n$(Get-SpeedText $n.spd) · $($Categories[$k].Label) $stText"
            })
        }
    }
    #endregion

    #region --- Checks ---
    $warnCount = 0
    function Add-Finding { param([string]$Level, [string]$Title, [string]$Text)
        $findings.Add([ordered]@{ level = $Level; title = $Title; text = $Text })
        if ($Level -eq 'warn') { $script:warnCount++ }
    }
    $script:warnCount = 0

    $single = @()
    foreach ($h in $hosts) { foreach ($g in $h.groups) {
        if ($g.type -ne 'VDS' -or $g.nics.Count -lt 2) { continue }
        $nb = @($g.nics | Where-Object { $_.nb } | ForEach-Object { $_.nb } | Sort-Object -Unique)
        if ($nb.Count -eq 1) { $single += "$($h.name) / $($g.label) -> $($nb[0])" }
    } }
    if ($single) { Add-Finding 'warn' "$($single.Count) VDS connected to a single switch" ($single -join '; ') }

    # Card redundancy: the uplinks of a VDS should not all sit on one physical card
    $oneCard = @(); $oneCardCount = 0; $noPci = $false
    foreach ($h in $hosts) { foreach ($g in $h.groups) {
        if ($g.type -ne 'VDS' -or $g.nics.Count -lt 2) { continue }
        if (@($g.nics | Where-Object { -not $_.pci }).Count) { $noPci = $true; continue }
        $cs = @($g.nics | ForEach-Object { $_.cardId } | Sort-Object -Unique)
        if ($cs.Count -eq 1) {
            $c = $h.cards | Where-Object { $_.id -eq $cs[0] } | Select-Object -First 1
            $oneCardCount += $h.count
            $oneCard += "$($h.name) / $($g.label): $(($g.nics | ForEach-Object { $_.nic }) -join ', ') on card $($cs[0]) ($($c.key), $($c.driver))"
        }
    } }
    $cardHosts = @($hosts | Where-Object { @($_.cards).Count -eq 1 -and @($_.cards[0].ports | Where-Object { $_ -notlike 'vusb*' }).Count -gt 1 })
    if ($oneCard) { Add-Finding 'warn' "$oneCardCount VDS with every uplink on one card" ("$($oneCard -join '; '). A failure of that card takes down every uplink of the VDS at once.$(if ($cardHosts) { " $((@($cardHosts) | ForEach-Object { $_.count } | Measure-Object -Sum).Sum) host(s) have a single card carrying all the physical uplinks of the host." })") }
    elseif (-not $noPci) { Add-Finding 'ok' 'Card redundancy OK' 'The uplinks of every VDS are spread over at least two physical cards.' }
    if ($noPci) { Add-Finding 'info' 'Card check incomplete' 'Some vmnics have no PCI address in the report: card redundancy not checked for them.' }
    else { Add-Finding 'ok' 'Switch redundancy OK' "Every VDS uplink set reaches at least two neighbor switches ($($switchNames -join ', '))." }

    $down = @($nicsAll | Where-Object { -not $_.up -and $_.swType -ne 'Unused' } | ForEach-Object { "$($_.card) $($_.nic)" })
    if ($down) { Add-Finding 'warn' "$($down.Count) vmnic(s) down on a switch" ($down -join ', ') }

    $noNb = @($nicsAll | Where-Object { $_.up -and -not $_.nb -and $_.nic -notlike 'vusb*' } | ForEach-Object { "$($_.card) $($_.nic)" })
    if ($noNb) { Add-Finding 'warn' "$($noNb.Count) vmnic(s) up without CDP/LLDP neighbor" ("$($noNb -join ', '). Check the discovery protocol (Listen/Both) on the switch and the VDS.") }

    $unk = @($hosts | ForEach-Object { $hostItem = $_; $_.groups | ForEach-Object { $grpItem = $_; $_.vmks | Where-Object { $_.cats -contains 'unk' } | ForEach-Object { "$($hostItem.name) $($_.vmk) ($($grpItem.label))" } } })
    $unkCount = (@($hosts | ForEach-Object { $hostItem = $_; $_.groups | ForEach-Object { $_.vmks | Where-Object { $_.cats -contains 'unk' } | ForEach-Object { $hostItem.count } } }) + 0 | Measure-Object -Sum).Sum
    if ($unk) { Add-Finding 'warn' "$unkCount VMkernel adapter(s) without service" ("$($unk -join ', '). No vSphere service and no NSX stack: leftover or manual adapter to check.") }

    $mtuIssues = @()
    foreach ($h in $hosts) { foreach ($g in $h.groups) {
        $gm = 0; [void][int]::TryParse("$($g.mtu)", [ref]$gm)
        foreach ($v in $g.vmks) {
            $vm = 0; [void][int]::TryParse("$($v.mtu)", [ref]$vm)
            if ($gm -gt 0 -and $vm -gt $gm) { $mtuIssues += "$($h.name) $($v.vmk) MTU $vm > $($g.label) MTU $gm" }
        }
        foreach ($n in $g.nics) {
            $pm = 0; [void][int]::TryParse("$($n.nbMtu)", [ref]$pm)
            if ($gm -gt 0 -and $pm -gt 0 -and $gm -gt $pm) { $mtuIssues += "$($h.name) $($n.nic): $($g.label) MTU $gm > $($n.nb) $($n.port) MTU $pm" }
        }
    } }
    if ($mtuIssues) { Add-Finding 'warn' "$($mtuIssues.Count) MTU issue(s)" ($mtuIssues -join '; ') }
    else { Add-Finding 'ok' 'MTU consistent' 'No VMkernel MTU above its switch MTU, no VDS MTU above the physical port MTU (CDP only).' }

    $mixed = @()
    foreach ($h in $hosts) { foreach ($g in $h.groups) {
        $sp = @($g.nics | Where-Object { $_.up } | ForEach-Object { $_.spd } | Sort-Object -Unique)
        if ($g.type -eq 'VDS' -and $sp.Count -gt 1) { $mixed += "$($h.name) / $($g.label): $(($sp | ForEach-Object { Get-SpeedText $_ }) -join ', ')" }
    } }
    if ($mixed) { Add-Finding 'warn' 'Mixed link speeds on a VDS' ($mixed -join '; ') }

    if ($variantWarn) { Add-Finding 'warn' 'More host configurations than -MaxHostsPerSite' ("$($variantWarn -join '; '). Every configuration is drawn, the diagram is wider. Hosts that differ are worth a look.") }
    $collapsed = @($hosts | Where-Object { $_.count -gt 1 })
    if ($collapsed) { Add-Finding 'info' 'Standard nodes' ("$(($collapsed | ForEach-Object { "$($_.name): $($_.members -join ', ')" }) -join ' | '). Every host is in the cabling table.") }
    $standby = @($cables | Where-Object { $_.st -eq 's' }).Count
    if ($standby -eq 0) { Add-Finding 'info' 'No standby uplink' 'Every VMkernel port group uses all its uplinks as active (e.g. load-based teaming): no dashed line in the diagram.' }
    if (@($cables | Where-Object { $_.st -eq 'i' -and $_.k -eq 'tep' }).Count -gt 0) {
        Add-Finding 'info' 'NSX TEP path inferred' 'TEP teaming is set in the NSX uplink profile, not visible in vCenter: drawn as dotted on every uplink of the VDS.'
    }
    $siteText = if ($siteOrder.Count -gt 1 -or $siteOrder[0]) { "$($siteOrder.Count) site(s): $(($siteOrder | Where-Object { $_ }) -join ', ') (from $(@($siteSource.Keys) -join ', '))." } else { 'No site found: use -SiteMap or -SiteRegex, or Get-VdsNetworkMap 1.1.0+ on a stretched vSAN cluster.' }
    Add-Finding 'info' 'Sites' $siteText
    #endregion

    $used = @($cables | ForEach-Object { $_.k }) + @($hosts | ForEach-Object { $_.groups | ForEach-Object { $_.vmks | ForEach-Object { $_.cats } } }) | Sort-Object -Unique
    $legend = [ordered]@{}
    foreach ($k in $Categories.Keys) { if ($used -contains $k) { $legend[$k] = [ordered]@{ c = $Categories[$k].Color; l = $Categories[$k].Label } } }

    $speedLegend = [ordered]@{}
    foreach ($r in $clUplinks) {
        $sp = 0; [void][int]::TryParse("$($r.SpeedMb)", [ref]$sp)
        $sc = Get-SpeedClass $sp ("$($r.LinkUp)" -eq 'True')
        if (-not $speedLegend.Contains($sc.Key)) { $speedLegend[$sc.Key] = [ordered]@{ c = $sc.Color; l = $sc.Label } }
    }
    $cabling = @($clUplinks | Sort-Object VMHost, Vmnic | ForEach-Object {
        [ordered]@{ h = ($_.VMHost -split '\.')[0]; n = $_.Vmnic; s = $(if ($_.SwitchType -eq 'Unused') { '(unused)' } else { $_.Switch }); u = $_.Uplink
            sp = (Get-SpeedText $(if ("$($_.LinkUp)" -eq 'True') { [int]"0$($_.SpeedMb)" } else { 0 })); nb = (Get-SwitchName $_.NeighborSwitch); p = $_.NeighborPort; pci = $_.PciSlot; drv = $_.Driver; site = $hostSite[$_.VMHost] }
    })
    $model = [ordered]@{
        title = "Network LLD - $cluster"; cluster = $cluster; source = (Split-Path -Path $prefixPath -Leaf)
        generated = (Get-Date -Format "yyyy-MM-dd HH:mm"); version = $ScriptVersion; year = (Get-Date).Year
        W = $diagW; H = $diagH; legend = $legend; sites = $sites.ToArray(); links = $links.ToArray(); dci = $dci.ToArray(); cloud = $cloud; separator = $separator
        switches = $switches.ToArray(); hosts = $hosts.ToArray(); cables = $cables.ToArray(); findings = $findings.ToArray(); speeds = $speedLegend; cabling = $cabling
        mirror = $mirror; full = $null
    }
    if ($ModelOnly) {
        [PSCustomObject]@{ Cluster = $cluster; Model = $model }
        continue
    }
    # Host picker of the HTML page: when hosts are grouped as standard nodes, the page also
    # carries the layout with every host drawn, re-packed in the browser for the hosts chosen
    $fm = $fullModels[$cluster]
    if ($fm -and @($hosts | Where-Object { $_.count -gt 1 }).Count) {
        $model.full = [ordered]@{ W = $fm.W; H = $fm.H; sites = $fm.sites; links = $fm.links; dci = $fm.dci; cloud = $fm.cloud; separator = $fm.separator; switches = $fm.switches; hosts = $fm.hosts; cables = $fm.cables }
    }

    foreach ($f in $findings) {
        $lvl = switch ($f.level) { 'warn' { 'WARN' } 'ok' { 'SUCCESS' } default { 'INFO' } }
        Write-Log "[$cluster] $($f.title): $($f.text)" $lvl
    }

    $safeCluster = $cluster -replace '[\\/:*?"<>|]', '_'
    $base = Join-Path $OutputFolder "$FilePrefix-$safeCluster-LLD"

    #region --- HTML ---
    if ($Format -contains 'Html') {
        $json = ($model | ConvertTo-Json -Depth 15 -Compress) -replace '</', '<\/'
        $page = $HtmlTemplate.Replace('__MODEL__', $json).Replace('__TITLE__', (ConvertTo-XmlText $model.title))
        Write-Utf8File "$base.html" $page
        $written.Add("$base.html")
    }
    #endregion

    #region --- draw.io ---
    if ($Format -contains 'DrawIo') {
        $cells = [System.Text.StringBuilder]::new()
        $script:cellId = 1
        function Add-Cell {
            param([string]$Value, [string]$Style, [double]$X, [double]$Y, [double]$W, [double]$H, [string]$Tip)
            $script:cellId++
            $id = "c$($script:cellId)"
            $tipAttr = if ($Tip) { " tooltip=`"$(ConvertTo-XmlText $Tip)`"" } else { "" }
            [void]$cells.Append("<object id=`"$id`" label=`"$(ConvertTo-XmlText $Value)`"$tipAttr><mxCell style=`"$Style`" vertex=`"1`" parent=`"1`"><mxGeometry x=`"$X`" y=`"$Y`" width=`"$W`" height=`"$H`" as=`"geometry`"/></mxCell></object>")
            return $id
        }
        $txt = 'text;html=1;strokeColor=none;fillColor=none;align=left;verticalAlign=middle;whiteSpace=wrap;fontFamily=Helvetica;'
        $siteFill = @('#eaf3fc', '#f4ecfb', '#eaf7f1', '#fdf1e6')
        $siteLine = @('#5b9bd5', '#9b6bd1', '#3aa57a', '#d98a3a')
        $si = 0
        foreach ($s in $sites) {
            $va = if ($s.bottomLabel) { 'bottom;spacingBottom=4' } else { 'top' }
            [void](Add-Cell $s.name "rounded=1;arcSize=3;whiteSpace=wrap;html=1;fillColor=$($siteFill[$si % 4]);strokeColor=$($siteLine[$si % 4]);dashed=1;verticalAlign=$va;align=left;spacingLeft=12;spacingTop=4;fontStyle=1;fontSize=14;fontColor=#0a2540;" $s.x $s.y $s.w $s.h "")
            $si++
        }
        foreach ($l in $links) {
            $script:cellId++
            [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" value=`"Inter-site link`" style=`"endArrow=none;html=1;strokeWidth=4;dashed=1;dashPattern=1 3;strokeColor=#0a2540;fontSize=11;labelBackgroundColor=#ffffff;`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$($l.x1)`" y=`"$($l.y1)`" as=`"sourcePoint`"/><mxPoint x=`"$($l.x2)`" y=`"$($l.y2)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
        }
        if ($separator) {
            $script:cellId++
            [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" style=`"endArrow=none;html=1;strokeWidth=2;dashed=1;dashPattern=12 6;strokeColor=#33506e;`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$($separator.x1)`" y=`"$($separator.y)`" as=`"sourcePoint`"/><mxPoint x=`"$($separator.x2)`" y=`"$($separator.y)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
            foreach ($l in $dci) {
                $script:cellId++
                [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" style=`"endArrow=none;html=1;strokeWidth=3;strokeColor=#0a2540;`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$($l.x1)`" y=`"$($l.y1)`" as=`"sourcePoint`"/><mxPoint x=`"$($l.x2)`" y=`"$($l.y2)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
            }
            [void](Add-Cell "<b>$($cloud.label)</b><br><font style='font-size:10px'>$($cloud.sub)</font>" "ellipse;shape=cloud;whiteSpace=wrap;html=1;fillColor=#ffffff;strokeColor=#0a2540;strokeWidth=2;fontSize=13;fontColor=#0a2540;" $cloud.x $cloud.y $cloud.w $cloud.h "")
        }
        foreach ($sw in $switches) {
            $lbl = "<b>$(ConvertTo-XmlText $sw.name)</b><br><font style='font-size:10px'>$(ConvertTo-XmlText $sw.info)</font>"
            $va = if ($sw.flip) { 'bottom;spacingBottom=4' } else { 'top;spacingTop=4' }
            [void](Add-Cell $lbl "rounded=1;arcSize=6;whiteSpace=wrap;html=1;fillColor=$($sw.fill);strokeColor=$($sw.fill);fontColor=$($sw.tc);verticalAlign=$va;align=left;spacingLeft=10;fontSize=13;" $sw.x $sw.y $sw.w $sw.h "")
            foreach ($p in $sw.ports) {
                if ($sw.flip) { [void](Add-Cell $p.label "$($txt)fontColor=#ffffff;fontSize=10;horizontal=0;align=right;" ($p.x - 8) ($sw.y + 16) 16 ($sw.h - 66) "") }
                else          { [void](Add-Cell $p.label "$($txt)fontColor=#ffffff;fontSize=10;horizontal=0;align=left;" ($p.x - 8) ($sw.y + 50) 16 ($sw.h - 66) "") }
                [void](Add-Cell "" "rounded=0;html=1;fillColor=$($p.fill);strokeColor=#ffffff;" ($p.x - 9) $p.my 18 14 $p.tip)
            }
        }
        foreach ($h in $hosts) {
            if ($h.count -gt 1) {
                # Stacked frames: this card stands for several identical hosts
                [void](Add-Cell "" "rounded=1;arcSize=2;html=1;fillColor=#ffffff;strokeColor=#9fb6cc;" ($h.x + 12) ($h.y - 12) $h.w $h.h "")
                [void](Add-Cell "" "rounded=1;arcSize=2;html=1;fillColor=#ffffff;strokeColor=#6f8aa6;" ($h.x + 6) ($h.y - 6) $h.w $h.h "")
            }
            $mem = if ($h.count -gt 1) { " <font style='font-size:10px'>$(ConvertTo-XmlText ($h.members -join ', '))</font>" } else { "" }
            $cardTxt = if (@($h.cards).Count) { " <font style='font-size:10px'>$(ConvertTo-XmlText ((@($h.cards) | ForEach-Object { "$($_.id) $($_.key) $($_.driver)" }) -join ' · '))</font>" } else { "" }
            $hl = "<b>$(ConvertTo-XmlText $h.name)</b>$mem$cardTxt$(if ($h.fd) { " <font style='font-size:10px'>(fault domain $(ConvertTo-XmlText $h.fd))</font>" })"
            [void](Add-Cell $hl "rounded=1;arcSize=2;whiteSpace=wrap;html=1;fillColor=#ffffff;strokeColor=#0a2540;strokeWidth=1.5;verticalAlign=top;align=left;spacingLeft=12;spacingTop=2;fontSize=14;fontColor=#0a2540;" $h.x $h.y $h.w $h.h $h.full)
            if ($h.vendor) {
                $vt = "$($h.vendor.n)$(if ($h.model) { " · $($h.model)" })"; $vw = 16 + $vt.Length * 6.6
                [void](Add-Cell "<b>$(ConvertTo-XmlText $vt)</b>" "rounded=1;arcSize=50;whiteSpace=wrap;html=1;fillColor=$($h.vendor.c);strokeColor=#ffffff;strokeWidth=1.5;fontColor=$($h.vendor.tc);fontSize=11;" ($h.x + $h.w - $vw - 16) ($h.y - 11) $vw 22 $h.full)
            }
            foreach ($g in $h.groups) {
                $gFill = switch ($g.type) { 'VDS' { '#e3eef9' } 'vSS' { '#eef0f2' } default { '#f7f7f7' } }
                [void](Add-Cell "" "rounded=1;arcSize=3;html=1;fillColor=$gFill;strokeColor=#9fb6cc;" $g.x $g.y $g.w $g.h "")
                $gl = "$($g.label)$(if ($g.type -eq 'VDS') { " · VDS · MTU $($g.mtu)" })"
                [void](Add-Cell $gl "$($txt)fontSize=10;fontStyle=1;fontColor=#33506e;" ($g.x + 6) ($g.ly - 14) ($g.w - 8) 20 "")
                foreach ($n in $g.nics) {
                    $nl = "<b>$(ConvertTo-XmlText $n.nic)</b><br><font style='font-size:9px'>$(ConvertTo-XmlText $(if ($n.ul) { $n.ul } else { $g.type })) · $(Get-SpeedText $n.spd)</font>"
                    $nStroke = if ($n.up) { '#0a2540' } else { '#ff5c8a;strokeWidth=2' }
                    if ($n.usb) { $nStroke += ';dashed=1' }
                    [void](Add-Cell $nl "rounded=1;whiteSpace=wrap;html=1;fillColor=$($n.fill);strokeColor=$nStroke;fontColor=#0a2540;fontSize=11;" $n.x $n.y $n.w $n.h "$($n.nic) $(if ($n.up) { 'up' } else { 'down' })")
                    if ($n.cardId) {
                        $cc = $CardColors[([int]$n.cardId.Substring(1) - 1) % $CardColors.Count]
                        [void](Add-Cell $n.cardId "rounded=1;arcSize=50;whiteSpace=wrap;html=1;fillColor=$cc;strokeColor=none;fontColor=#ffffff;fontSize=9;fontStyle=1;" ($n.x + $n.w - 22) ($n.y - 7) 24 15 "Card $($n.cardId) · PCI $($n.pci) · $($n.driver)")
                    }
                }
                foreach ($v in $g.vmks) {
                    $c = $Categories[$v.cats[0]].Color
                    $vl = "<b>$(ConvertTo-XmlText $v.vmk)</b> <font color='$c'><b>$(ConvertTo-XmlText $v.label)</b></font><br><font style='font-size:9px'>$(ConvertTo-XmlText $v.line2)</font>"
                    $stroke = if ($v.cats -contains 'unk') { '#ff5c8a;strokeWidth=2' } else { '#b8c7d6' }
                    [void](Add-Cell $vl "rounded=1;arcSize=6;whiteSpace=wrap;html=1;fillColor=#ffffff;strokeColor=$stroke;align=left;verticalAlign=top;spacingLeft=10;fontSize=11;fontColor=#0a2540;" $v.x $v.y $v.w $v.h $v.tip)
                    [void](Add-Cell "" "rounded=0;html=1;fillColor=$c;strokeColor=none;" $v.x $v.y 5 $v.h "")
                    foreach ($d in $v.dots) {
                        $ds = switch ($d.st) { 'a' { "shape=ellipse;perimeter=ellipsePerimeter;html=1;fillColor=$c;strokeColor=$c;" } 's' { "shape=ellipse;perimeter=ellipsePerimeter;html=1;fillColor=#ffffff;strokeColor=$c;strokeWidth=2;" } default { "shape=ellipse;perimeter=ellipsePerimeter;html=1;fillColor=#ffffff;strokeColor=$c;dashed=1;dashPattern=1 1;" } }
                        [void](Add-Cell "" $ds ($d.x - 4.5) ($d.y - 4.5) 9 9 "")
                    }
                }
            }
        }
        # Cables last, over the hosts and switches: visible up to the vmnic and the switch port
        foreach ($cb in $cables) {
            $script:cellId++
            $dash = switch ($cb.st) { 's' { 'dashed=1;dashPattern=3.5 2.2;' } 'i' { 'dashed=1;dashPattern=1 3;' } default { '' } }
            $style = "endArrow=none;startArrow=none;html=1;curved=1;strokeWidth=$($cb.w);strokeColor=$($cb.c);$dash"
            $my = ($cb.y1 + $cb.y2) / 2
            [void]$cells.Append("<object id=`"c$($script:cellId)`" label=`"`" tooltip=`"$(ConvertTo-XmlText $cb.tip)`"><mxCell style=`"$style`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$($cb.x1)`" y=`"$($cb.y1)`" as=`"sourcePoint`"/><mxPoint x=`"$($cb.x2)`" y=`"$($cb.y2)`" as=`"targetPoint`"/><Array as=`"points`"><mxPoint x=`"$($cb.x1)`" y=`"$($my)`"/><mxPoint x=`"$($cb.x2)`" y=`"$($my)`"/></Array></mxGeometry></mxCell></object>")
        }
        # Legend
        $ly = $diagH + 10; $lx = 40
        [void](Add-Cell "<b>$(ConvertTo-XmlText $model.title)</b> · $($model.generated) · source $(ConvertTo-XmlText $model.source) · New-VdsLldDiagram $ScriptVersion · Made by valentin@vcollin.com · © $((Get-Date).Year) Valentin Collin" "$($txt)fontSize=12;fontColor=#0a2540;" $lx $ly 1300 22 "")
        [void](Add-Cell "Made by valentin@vcollin.com · © $((Get-Date).Year) Valentin Collin" "$($txt)align=right;fontSize=12;fontStyle=1;fontColor=#6f8aa6;" ($diagW - 420) ($diagH - 28) 400 20 "")
        $ly += 30
        foreach ($k in $legend.Keys) {
            $script:cellId++
            [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" style=`"endArrow=none;html=1;strokeWidth=3;strokeColor=$($legend[$k].c);`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$lx`" y=`"$($ly + 10)`" as=`"sourcePoint`"/><mxPoint x=`"$($lx + 30)`" y=`"$($ly + 10)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
            [void](Add-Cell $legend[$k].l "$($txt)fontSize=11;" ($lx + 36) $ly 120 20 "")
            $lx += 165
        }
        $lx = 40; $ly += 28
        foreach ($sk in $speedLegend.Keys) {
            [void](Add-Cell "" "rounded=1;html=1;fillColor=$($speedLegend[$sk].c);strokeColor=#0a2540;" $lx ($ly + 3) 26 14 "")
            [void](Add-Cell "vmnic $($speedLegend[$sk].l)" "$($txt)fontSize=11;" ($lx + 32) $ly 110 20 "")
            $lx += 150
        }
        $lx = 40; $ly += 28
        foreach ($ls in @(@('', 'Active uplink'), @('dashed=1;dashPattern=3.5 2.2;', 'Passive (standby) uplink'), @('dashed=1;dashPattern=1 3;', 'Inferred (NSX TEP, Standard vSwitch)'))) {
            $script:cellId++
            [void]$cells.Append("<mxCell id=`"c$($script:cellId)`" style=`"endArrow=none;html=1;strokeWidth=3;strokeColor=#0a2540;$($ls[0])`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$lx`" y=`"$($ly + 10)`" as=`"sourcePoint`"/><mxPoint x=`"$($lx + 40)`" y=`"$($ly + 10)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
            [void](Add-Cell $ls[1] "$($txt)fontSize=11;" ($lx + 46) $ly 230 20 "")
            $lx += 280
        }
        $lx = 40; $ly += 28
        [void](Add-Cell "Line color = traffic · Line width = link speed · Dot under a vmnic = uplink used by the VMkernel adapter (ring = standby)" "$($txt)fontSize=11;fontColor=#33506e;" $lx $ly 1100 20 "")

        $xml = "<mxfile host=`"New-VdsLldDiagram`" version=`"$ScriptVersion`"><diagram id=`"lld`" name=`"$(ConvertTo-XmlText $cluster)`"><mxGraphModel dx=`"$diagW`" dy=`"$($ly + 40)`" grid=`"0`" gridSize=`"10`" guides=`"1`" tooltips=`"1`" connect=`"0`" arrows=`"0`" fold=`"1`" page=`"0`" pageScale=`"1`" math=`"0`" shadow=`"0`"><root><mxCell id=`"0`"/><mxCell id=`"1`" parent=`"0`"/>$($cells.ToString())</root></mxGraphModel></diagram></mxfile>"
        Write-Utf8File "$base.drawio" $xml
        $written.Add("$base.drawio")
    }
    #endregion

    if ($PassThru) {
        [PSCustomObject]@{
            Cluster  = $cluster
            Hosts    = $hostNames.Count
            Sites    = (@($siteOrder | Where-Object { $_ }) -join ', ')
            Warnings = $script:warnCount
            Findings = @($findings | Where-Object { $_.level -eq 'warn' } | ForEach-Object { $_.title })
            Html     = $(if ($Format -contains 'Html') { "$base.html" } else { "" })
            DrawIo   = $(if ($Format -contains 'DrawIo') { "$base.drawio" } else { "" })
        }
    }
}

foreach ($f in $written) { Write-Log "Written: $f" "SUCCESS" }

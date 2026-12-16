<#
.SYNOPSIS
    Draws the network overview of a whole VCF instance, or of one workload domain, from the
    CSV reports of Get-VdsNetworkMap.ps1: workload domains, clusters, neighbor switches and
    sites, with the aggregated links between clusters and switches and the VMkernel networks
    (VLAN, subnet, MTU) of each cluster. Writes an interactive HTML page and an editable
    draw.io file.

.DESCRIPTION
    Works offline: it only reads the CSV files written by Get-VdsNetworkMap.ps1 (no vCenter
    connection, no PowerCLI). It is the high-level companion of New-VdsLldDiagram.ps1: the LLD
    shows every vmnic and VMkernel adapter of one cluster, the overview shows every cluster
    of every domain on one page.

    Input: the output folder of Get-VcfNetworkMap.ps1 (one subfolder per workload domain,
    plus a domains.csv file with the domain type and vCenter), or any folder that holds
    Get-VdsNetworkMap.ps1 reports: each subfolder (or each report in the folder itself) is
    one domain, named after the subfolder (or the file prefix).

    Views (-View):
      Global  one page with every domain. In the HTML page, the domain buttons highlight one
              domain and dim the others.
      Domain  one page per workload domain, with only its clusters and switches.

    Each view is drawn with icons, the details are in the tooltips and the tables:
      - the neighbor switches (CDP / LLDP) as 1U switches in the vendor color with vendor and
        model (Cisco, Arista, Juniper, Dell, HPE / Aruba, NVIDIA...), the used ports lit in
        the link speed color, grouped by site. With two sites, the switches of the first site are drawn
        above the domains and the switches of the second site below them, so a stretched
        cluster links up and down;
      - the domains as frames with a MGMT / VI badge, and one card per cluster: one ESXi
        server icon per site, in the server vendor color with vendor and model (Dell, HPE,
        Lenovo, Cisco, Supermicro...), stacked with a "xN" badge for N hosts, its vmnic ports
        colored by speed, one pill per traffic type (MGMT, vMotion, vSAN, NSX TEP...; VLAN, subnet
        and MTU in the tooltip) and a red badge with the number of warnings. In the HTML page,
        the diagram zooms (mouse wheel, buttons) and pans (drag), and a click on a cluster opens its LLD (New-VdsLldDiagram.ps1) when the file is found;
      - one line per cluster and switch, labeled with the number of links and their speed
        ("8 x 25G"). Line color = speed, line width = speed and number of links;
      - checks across domains: VDS cabled to one switch only, VLAN used for two subnets on
        the same switch, MTU differences for the same service, switches shared by domains,
        VMkernel adapters without service, vmnics without neighbor;
      - the VMkernel network table and the switch table.

    Sites, in this order: -SiteMap file (switch or host name -> site), -SiteRegex on the
    switch name, then automatic detection: switches cabled together form a group, and the
    site is the first switch name token that is the same within each group
    ("SW-NLDW6_1_05_A" -> NLDW6). A host takes the site of most of its switches, then its
    vSAN fault domain.

    Output files (in -OutputFolder, by default the input folder):
      VCF-Network-Overview.html / .drawio       global view
      <domain>-Network-Overview.html / .drawio  domain view, in the domain subfolder

.PARAMETER InputPath
    Output folder of Get-VcfNetworkMap.ps1, a folder that holds Get-VdsNetworkMap.ps1
    reports (in subfolders or not), or the path of one *-Uplinks.csv report. Default: the
    current folder.

.PARAMETER DomainName
    Only these domains (wildcards allowed). Default: all domains found.

.PARAMETER View
    Global, Domain or both (default).

.PARAMETER SiteMap
    CSV file with the columns Name and Site: switch or host name (wildcards allowed) -> site.

.PARAMETER SiteRegex
    Regular expression on the switch name; the first capture group (or the whole match) is
    the site name. Example: '^SW-([^_]+)_' turns "SW-NLDW6_1_05_A" into NLDW6.

.PARAMETER NoSiteAutoDetect
    No automatic site detection from the switch names.

.PARAMETER Format
    Html, DrawIo or both (default).

.PARAMETER OutputFolder
    Folder of the global view. Default: the input folder. The domain views are written in
    the domain subfolders when the input has them, otherwise in this folder.

.PARAMETER Title
    Title of the global view. Default: "VCF network overview".

.PARAMETER PassThru
    Returns one object per file set written (View, Domain, Html, DrawIo).

.EXAMPLE
    .\New-VcfNetworkOverview.ps1 -InputPath .\VcfNetworkMap-20261216-112751

    Global view and one view per domain, from the output folder of Get-VcfNetworkMap.ps1.

.EXAMPLE
    .\New-VcfNetworkOverview.ps1 -InputPath .\VcfNetworkMap-20261216-112751 -View Domain -DomainName "*w01*"

    Only the view of the domains whose name contains w01.

.EXAMPLE
    .\New-VcfNetworkOverview.ps1 -InputPath C:\Reports -View Global -SiteRegex '^SW-([^_]+)_' -Format Html

    Global view of reports collected by hand (one subfolder per vCenter), sites from the
    switch names, HTML only.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SkipCertificateCheck

    Get-VcfNetworkMap.ps1 1.1.0+ runs this script by itself after the collection and links
    the overviews from its index.html page.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.2.0
    Changelog:
      1.2.0 (2026-12-16) - HTML page: zoom (mouse wheel, double-click, + / - / Width / Fit / 1:1
                           buttons, keys + - 0) and pan (drag).
      1.1.0 (2026-12-16) - Vendor: server icons in the server vendor color with vendor and model
                           (HostVendor / HostModel of Get-VdsNetworkMap 1.2.0+), switches in the
                           switch vendor color with vendor and model (CDP / LLDP), vendor legend,
                           ESXi hardware table. Signature "Made by valentin@vcollin.com" and
                           copyright on the diagrams.
      1.0.0 (2026-12-16) - First version: global and per domain network overview (HTML and
                           draw.io) from Get-VdsNetworkMap reports: domains, clusters, switches
                           per site, aggregated links, VMkernel networks, cross-domain checks.

    Windows PowerShell 5.1 or PowerShell 7+. No module needed.
    Same CSV files as New-VdsLldDiagram.ps1 (Get-VdsNetworkMap.ps1 1.0.0+, 1.1.0+ for the
    vSAN fault domain).
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false, Position = 0)]
    [string]$InputPath = ".",

    [Parameter(Mandatory = $false)]
    [string[]]$DomainName,

    [Parameter(Mandatory = $false)]
    [ValidateSet("Global", "Domain")]
    [string[]]$View = @("Global", "Domain"),

    [Parameter(Mandatory = $false)]
    [string]$SiteMap,

    [Parameter(Mandatory = $false)]
    [string]$SiteRegex,

    [Parameter(Mandatory = $false)]
    [switch]$NoSiteAutoDetect,

    [Parameter(Mandatory = $false)]
    [ValidateSet("Html", "DrawIo")]
    [string[]]$Format = @("Html", "DrawIo"),

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder,

    [Parameter(Mandatory = $false)]
    [string]$Title = "VCF network overview",

    [Parameter(Mandatory = $false)]
    [switch]$PassThru
)

$ScriptVersion = "1.2.0"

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
    $first = Get-Content -Path $Path -TotalCount 1 -Encoding UTF8
    $delim = if ($first -match ';') { ';' } else { ',' }
    return @(Import-Csv -Path $Path -Delimiter $delim -Encoding UTF8)
}

# "SW-A(SAL2045VX69)" -> "SW-A"
function Get-SwitchName {
    param([string]$Name)
    return ($Name -replace '\([^)]*\)\s*$', '').Trim()
}

function Get-SpeedText {
    param([int]$SpeedMb)
    if ($SpeedMb -le 0) { return "down" }
    if ($SpeedMb -ge 1000) { return "$([math]::Round($SpeedMb / 1000, 1))G" }
    return "$($SpeedMb)M"
}

# Line color and legend label by link speed
function Get-SpeedClass {
    param([int]$SpeedMb)
    if ($SpeedMb -le 0)     { return @{ Key = 'down'; Color = '#ff5c8a'; Label = 'Down' } }
    if ($SpeedMb -le 1000)  { return @{ Key = '1g';   Color = '#7f93a8'; Label = '1G or less' } }
    if ($SpeedMb -le 10000) { return @{ Key = '10g';  Color = '#2f7fe0'; Label = '10G' } }
    if ($SpeedMb -le 25000) { return @{ Key = '25g';  Color = '#139a6a'; Label = '25G' } }
    if ($SpeedMb -le 50000) { return @{ Key = '50g';  Color = '#c98a00'; Label = '40/50G' } }
    return @{ Key = '100g'; Color = '#c03b8f'; Label = '100G+' }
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

# "10.150.2.11" + "255.255.255.0" -> "10.150.2.0/24"
function Get-SubnetText {
    param($Vmk)
    if ("$($Vmk.Dhcp)" -eq 'True') { return 'DHCP' }
    $ip = "$($Vmk.IPv4)".Trim()
    if (-not $ip) { return '' }
    if ($ip -like '169.254.*') { return 'link-local' }
    try {
        $ipBytes = [System.Net.IPAddress]::Parse($ip).GetAddressBytes()
        $maskBytes = [System.Net.IPAddress]::Parse("$($Vmk.SubnetMask)".Trim()).GetAddressBytes()
    } catch { return $ip }
    $net = for ($i = 0; $i -lt 4; $i++) { $ipBytes[$i] -band $maskBytes[$i] }
    $bits = 0
    foreach ($b in $maskBytes) { $bits += ([Convert]::ToString($b, 2) -replace '0', '').Length }
    return "$($net -join '.')/$bits"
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

# Automatic site detection over every domain: switches cabled to the same hosts form a group
# (a leaf pair, a rack...). The site is the first switch name token that is the same within
# each group and not generic; groups with the same token share the site ("SW-NLDW6_1_05_A"
# and "SW-NLDW6_1_07_A" -> NLDW6). A token that gives two sites or more wins over one that
# gives a single site.
function Get-AutoSiteGlobal {
    param($Rows, [string[]]$Switches)
    $result = @{}
    if (-not $Switches -or $Switches.Count -eq 0) { return $result }
    $adj = @{}
    foreach ($r in $Rows) {
        if (-not $r.NeighborSwitch) { continue }
        $sKey = "s:" + (Get-SwitchName $r.NeighborSwitch); $hKey = "h:" + $r.VMHost
        foreach ($pair in @(@($sKey, $hKey), @($hKey, $sKey))) {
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
            $cur = $q.Dequeue()
            foreach ($nb in $adj[$cur]) { if (-not $comp.ContainsKey($nb)) { $comp[$nb] = $n; $q.Enqueue($nb) } }
        }
    }
    $tok = @{}
    foreach ($sw in $Switches) { $tok[$sw] = @($sw -split '[-_.\s]+' | Where-Object { $_ }) }
    $groups = @($Switches | Group-Object { $comp["s:$_"] })
    $maxLen = ($Switches | ForEach-Object { $tok[$_].Count } | Measure-Object -Maximum).Maximum
    $generic = '^(sw|switch|leaf|tor|spine|core|bl|lf|n\d+k|\d{1,3}|[a-d])$'
    for ($pass = 0; $pass -lt 2; $pass++) {
        for ($i = 0; $i -lt $maxLen; $i++) {
            $vals = @(); $ok = $true
            foreach ($g in $groups) {
                $u = @($g.Group | ForEach-Object { $t = $tok[$_]; if ($i -lt $t.Count) { $t[$i] } else { '' } } | Sort-Object -Unique)
                if ($u.Count -ne 1 -or -not $u[0] -or $u[0] -match $generic) { $ok = $false; break }
                $vals += $u[0]
            }
            if (-not $ok) { continue }
            $distinct = @($vals | Sort-Object -Unique).Count
            if ($pass -eq 0 -and $distinct -lt 2) { continue }
            for ($j = 0; $j -lt $groups.Count; $j++) { foreach ($sw in $groups[$j].Group) { $result[$sw] = $vals[$j] } }
            return $result
        }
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

# Link from a page in $From to the file $Target: relative when the target is in the same
# folder or below it
function Get-RelativeLink {
    param([string]$From, [string]$Target)
    if (-not $Target) { return "" }
    $base = $From.TrimEnd('\', '/')
    if ($Target.StartsWith($base + [System.IO.Path]::DirectorySeparatorChar) -or $Target.StartsWith($base + '/')) {
        return (($Target.Substring($base.Length + 1) -split '[\\/]') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    }
    return ([uri]$Target).AbsoluteUri
}

#endregion

#region --- Traffic categories and layout constants ---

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
    unk     = @{ Color = '#ff5c8a'; Label = 'No service' }
}
$CatOrder = @($Categories.Keys)

# Names in capitals, never reused in lower case (PowerShell names are case-insensitive)
$OV_MARGIN   = 40    # page margin
$OV_CARD_MINW = 320  # cluster card minimum width
$OV_CARD_G   = 26    # gap between cluster cards
$OV_DOM_PAD  = 18    # domain frame padding
$OV_DOM_HDR  = 44    # domain frame header
$OV_DOM_G    = 48    # gap between domains
$OV_SRV_W    = 122   # ESXi server icon width
$OV_SRV_H    = 56    # ESXi server icon height
$OV_SRV_G    = 44    # gap between the server icons of two sites
$OV_SRV_Y    = 52    # top of the server icon in a card
$OV_PILL_Y   = 150   # top of the service pills in a card
$OV_SW_W     = 188   # switch width
$OV_SW_H     = 48    # switch height
$OV_SW_G     = 22    # gap between switches
$OV_SITE_G   = 56    # gap between sites in one row
$OV_LINKS_H  = 190   # vertical room for the links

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

#region --- HTML template ---

$HtmlTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__TITLE__</title>
<style>
:root{--ink:#0a2540;--mute:#4b6178;--line:#d8e2ec;--sea:#0a2540}
*{box-sizing:border-box;min-width:0}
body{margin:0;background:#fff;color:var(--ink);font:15px/1.5 "Segoe UI",system-ui,sans-serif}
header{background:var(--sea);color:#fff;padding:20px 24px 4px}
h1{font-weight:300;font-size:34px;line-height:1.1;margin:0 0 6px}
header p{color:#c9e4f7;margin:0 0 10px;font-size:14px}
.bar{display:flex;flex-wrap:wrap;gap:8px;padding:8px 0 14px}
.bar button{font:600 13px "Segoe UI",sans-serif;min-height:38px;padding:0 14px;border-radius:19px;border:1px solid #2c4d70;background:#0f3157;color:#fff;cursor:pointer}
.bar button[aria-pressed=true]{background:#fff;color:var(--sea)}
.bar button:focus-visible{outline:3px solid #ff5c8a;outline-offset:2px}
.stage{position:relative;background:#f3f6fa;overflow:hidden;border-bottom:1px solid #d8e2ec;touch-action:none;cursor:grab;height:70vh}
.stage.drag{cursor:grabbing}.stage:focus-visible{outline:3px solid #ff5c8a;outline-offset:-3px}
#svg{display:block;width:100%;height:100%;user-select:none}
.zoom{position:absolute;right:12px;top:12px;display:flex;gap:4px;align-items:center;background:#ffffff;border:1px solid #c9d6e3;border-radius:10px;padding:4px;box-shadow:0 2px 8px rgba(10,37,64,.15);cursor:default}
.zoom button{min-width:36px;height:34px;border:0;border-radius:7px;background:#eef3f8;color:#0a2540;font:600 15px "Segoe UI",sans-serif;cursor:pointer;padding:0 10px}
.zoom button:hover{background:#dbe7f3}.zoom button:focus-visible{outline:3px solid #ff5c8a}
.zoom .zp{min-width:52px;text-align:center;font:600 12.5px "Segoe UI",sans-serif;color:#33506e}
.zhint{position:absolute;left:12px;bottom:8px;font-size:12px;color:#6f8aa6;pointer-events:none;background:rgba(243,246,250,.85);padding:1px 6px;border-radius:6px}
#svg a{cursor:pointer}#svg a:hover .card{stroke-width:2.5}
.key{color:#33506e;font-size:13px;padding:8px 24px 14px;background:#f3f6fa;margin:0;display:flex;flex-wrap:wrap;gap:6px 18px;align-items:center}
.key i{display:inline-block;width:26px;height:4px;border-radius:2px;vertical-align:3px;margin-right:6px}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;padding:5px 8px;border-bottom:1px solid var(--line);vertical-align:top}th{color:var(--mute);font-weight:600}
.scroll{overflow-x:auto;max-height:520px}
main{padding:10px 24px 40px;max-width:1400px}
h2{font-size:24px;margin:26px 0 12px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,320px),1fr));gap:16px}
.f{border-left:4px solid var(--line);padding:2px 0 2px 12px}.f b{display:block}
.f.warn{border-color:#ff5c8a}.f.ok{border-color:#19c98f}
.sv{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px}
footer{color:var(--mute);font-size:12px;padding:0 24px 30px}
svg text{font-family:"Segoe UI",system-ui,sans-serif}
.halo{paint-order:stroke;stroke:#f3f6fa;stroke-width:4px;stroke-linejoin:round}.halo2{paint-order:stroke;stroke:#fbfcfd;stroke-width:5px;stroke-linejoin:round}
@media(prefers-reduced-motion:no-preference){svg [data-d]{transition:opacity .2s}}
</style></head><body>
<header><h1 id="ttl"></h1><p id="sub"></p><div class="bar" id="bar"></div></header>
<div class="stage" id="stage"><svg id="svg" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Network overview"></svg><div class="zoom"><button data-z="out" title="Zoom out (-)" aria-label="Zoom out">&#8722;</button><span class="zp">100%</span><button data-z="in" title="Zoom in (+)" aria-label="Zoom in">+</button><button data-z="width" title="Fit to the window width">Width</button><button data-z="fit" title="Whole diagram (0)">Fit</button><button data-z="one" title="Actual size">1:1</button></div><div class="zhint">Wheel: zoom · drag: pan · double-click: zoom in (Shift: out)</div></div>
<div class="key" id="key"></div>
<main><h2>Checks</h2><div class="grid" id="finds"></div>
<h2>VMkernel networks</h2><div class="scroll"><table><thead><tr><th>Domain</th><th>Cluster</th><th>Service</th><th>VDS / switch</th><th>Port group</th><th>VLAN</th><th>Subnet</th><th>MTU</th><th>Hosts</th></tr></thead><tbody id="nets"></tbody></table></div>
<h2>ESXi hardware</h2><div class="scroll"><table><thead><tr><th>Domain</th><th>Cluster</th><th>Site</th><th>Hosts</th><th>Vendor</th><th>Model</th><th>ESXi</th></tr></thead><tbody id="hw"></tbody></table></div>
<h2>Switches</h2><div class="scroll"><table><thead><tr><th>Switch</th><th>Vendor</th><th>Site</th><th>Platform</th><th>Mgmt address</th><th>Ports</th><th>Domains</th><th>Clusters</th></tr></thead><tbody id="sws"></tbody></table></div></main>
<footer id="foot"></footer>
<script>
{
const M=__MODEL__;
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const arr=a=>a==null?[]:Array.isArray(a)?a:[a];
document.getElementById('ttl').textContent=M.title;
document.getElementById('sub').textContent=`${M.subtitle} · generated ${M.generated}`;
document.getElementById('foot').innerHTML=`New-VcfNetworkOverview ${esc(M.version)} · Made by <a href="mailto:valentin@vcollin.com">valentin@vcollin.com</a> · © ${esc(M.year)} Valentin Collin`;
const o=[];
const P=s=>{const t=s.tip?`<title>${esc(s.tip)}</title>`:'';
 if(s.t==='r')return `<rect x="${s.x}" y="${s.y}" width="${s.w}" height="${s.h}" rx="${s.r}" fill="${esc(s.f)}" stroke="${esc(s.s)}" stroke-width="${s.sw}"${s.da?` stroke-dasharray="${esc(s.da)}"`:''}${s.op?` fill-opacity="${s.op}"`:''}>${t}</rect>`;
 if(s.t==='c')return `<circle cx="${s.x}" cy="${s.y}" r="${s.r}" fill="${esc(s.f)}" stroke="${esc(s.s)}" stroke-width="${s.sw}"/>`;
 return `<text${s.h?' class="halo2"':''} x="${s.x}" y="${s.y}" font-size="${s.z}" ${s.b?'font-weight="700"':''} fill="${esc(s.f)}" text-anchor="${s.a}">${t}${esc(s.v)}</text>`};
const G=it=>{const inner=(it.tip?`<title>${esc(it.tip)}</title>`:'')+arr(it.p).map(P).join('');
 return `<g data-d="${esc(it.d)}">${it.href?`<a href="${esc(it.href)}" target="_blank">${inner}</a>`:inner}</g>`};
arr(M.items).filter(i=>i.layer<2).forEach(i=>o.push(G(i)));
arr(M.links).forEach(l=>{const my=(l.y1+l.y2)/2;
 o.push(`<g data-d="${esc(l.dom)}"><path d="M${l.x1},${l.y1} C${l.x1},${my} ${l.x2},${my} ${l.x2},${l.y2}" fill="none" stroke="${esc(l.c)}" stroke-width="${l.w}" stroke-opacity=".85"><title>${esc(l.tip)}</title></path><text class="halo" x="${l.lx}" y="${l.ly}" text-anchor="middle" fill="#33506e" font-size="11" font-weight="600">${esc(l.label)}${l.down?`<tspan fill="#c0264f"> · ${l.down} down</tspan>`:''}<title>${esc(l.tip)}</title></text></g>`)});
arr(M.items).filter(i=>i.layer>=2).forEach(i=>o.push(G(i)));
o.push(`<a href="mailto:valentin@vcollin.com"><text x="${M.W-16}" y="${M.H-12}" text-anchor="end" font-size="12.5" font-weight="600" fill="#6f8aa6">Made by valentin@vcollin.com · © ${M.year} Valentin Collin</text></a>`);const svg=document.getElementById('svg');svg.innerHTML=o.join('');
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
PZ(svg,document.getElementById('stage')).load(M.W,M.H);
const doms=arr(M.domains).map(d=>d.name),bar=document.getElementById('bar');let focus=null;
if(doms.length>1){bar.innerHTML=doms.map(d=>`<button data-k="${esc(d)}" aria-pressed="false">${esc(d)}</button>`).join('');
 bar.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;focus=focus===b.dataset.k?null:b.dataset.k;
  bar.querySelectorAll('button').forEach(x=>x.setAttribute('aria-pressed',x.dataset.k===focus));
  svg.querySelectorAll('[data-d]').forEach(el=>{el.style.opacity=!focus||el.dataset.d.split('|').includes(focus)?1:.12})})}
document.getElementById('key').innerHTML='<span>×N = N hosts with the same layout · ports and lines colored by speed · "8×25G" = 8 vmnics at 25G · red badge = warnings · hover for details, click a cluster for its LLD</span>'+arr(M.speeds).map(s=>`<span><i style="background:${esc(s.c)}"></i>${esc(s.l)}</span>`).join('')+arr(M.services).map(s=>`<span><b class="sv" style="background:${esc(s.c)}"></b>${esc(s.l)}</span>`).join('')+arr(M.vendors).map(s=>`<span><b class="sv" style="background:${esc(s.c)};width:18px"></b>${esc(s.l)}</span>`).join('');
document.getElementById('finds').innerHTML=arr(M.findings).map(f=>`<div class="f ${esc(f.level)}"><b>${esc(f.title)}</b>${esc(f.text)}</div>`).join('');
const rows=(id,a)=>document.getElementById(id).innerHTML=arr(a).map(r=>`<tr>${Object.values(r).map(c=>`<td>${esc(c)}</td>`).join('')}</tr>`).join('');
rows('nets',M.networks);rows('sws',M.switchTable);rows('hw',M.hardware);
}
</script></body></html>
'@

#endregion

#region --- Input ---

$InputPath = $InputPath.TrimEnd('\', '/')
if (-not $InputPath) { $InputPath = "." }
$sources = [System.Collections.Generic.List[object]]::new()
$manifest = @()
if (Test-Path -Path $InputPath -PathType Container) {
    $rootFolder = (Resolve-Path $InputPath).Path.TrimEnd('\', '/')
    $manifestPath = Join-Path $rootFolder "domains.csv"
    if (Test-Path -Path $manifestPath -PathType Leaf) {
        $manifest = @(Import-DelimitedFile $manifestPath)
        Write-Log "Domain list read from $manifestPath ($($manifest.Count) domain(s))"
    }
    $found = @(Get-ChildItem -Path $rootFolder -Filter "*-Uplinks.csv" -File -Recurse -Depth 1 -ErrorAction SilentlyContinue)
    foreach ($dirGroup in @($found | Group-Object DirectoryName | Sort-Object Name)) {
        $latest = $dirGroup.Group | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        $prefix = $latest.FullName -replace '-Uplinks\.csv$', ''
        $folder = $latest.DirectoryName.TrimEnd('\', '/')
        $isRoot = ($folder -eq $rootFolder)
        $folderLeaf = Split-Path -Path $folder -Leaf
        $m = $manifest | Where-Object { $_.Folder -eq $folderLeaf -or (-not $isRoot -and $_.Domain -eq $folderLeaf) } | Select-Object -First 1
        $name = if ($m) { $m.Domain } elseif ($isRoot) { Split-Path -Path $prefix -Leaf } else { $folderLeaf }
        $sources.Add([PSCustomObject]@{
            Name = $name; Type = $(if ($m) { "$($m.Type)" } else { "" }); VCenter = $(if ($m) { "$($m.VCenter)" } else { "" })
            Version = $(if ($m) { "$($m.Version)" } else { "" }); Folder = $folder; Prefix = $prefix; IsRoot = $isRoot
        })
    }
} else {
    $prefix = $InputPath -replace '-(Uplinks|VMkernel|PortGroups)\.csv$', ''
    if (-not (Test-Path -Path "$prefix-Uplinks.csv" -PathType Leaf)) {
        Write-Log "Report not found: $prefix-Uplinks.csv" "ERROR"
        exit 1
    }
    $full = (Resolve-Path "$prefix-Uplinks.csv").Path -replace '-Uplinks\.csv$', ''
    $rootFolder = Split-Path -Path $full -Parent
    $sources.Add([PSCustomObject]@{ Name = (Split-Path -Path $full -Leaf); Type = ""; VCenter = ""; Version = ""; Folder = $rootFolder; Prefix = $full; IsRoot = $true })
}
if ($DomainName) {
    $kept = @($sources | Where-Object { $d = $_.Name; @($DomainName | Where-Object { $d -like $_ }).Count -gt 0 })
    $sources = [System.Collections.Generic.List[object]]::new(); foreach ($k in $kept) { $sources.Add($k) }
}
if ($sources.Count -eq 0) {
    Write-Log "No *-Uplinks.csv report found in $InputPath (or its subfolders)$(if ($DomainName) { ' for -DomainName ' + ($DomainName -join ', ') })." "ERROR"
    exit 1
}
if (-not $OutputFolder) { $OutputFolder = $rootFolder }
if (-not (Test-Path -Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
$OutputFolder = (Resolve-Path $OutputFolder).Path.TrimEnd('\', '/')

$allUplinks = [System.Collections.Generic.List[object]]::new()
$allVmks = [System.Collections.Generic.List[object]]::new()
foreach ($src in $sources) {
    $upFile = "$($src.Prefix)-Uplinks.csv"; $vmkFile = "$($src.Prefix)-VMkernel.csv"
    $ups = Import-DelimitedFile $upFile
    $vks = if (Test-Path -Path $vmkFile -PathType Leaf) { Import-DelimitedFile $vmkFile } else { @() }
    foreach ($r in $ups) { $r | Add-Member -NotePropertyName OvDomain -NotePropertyValue $src.Name -Force; $allUplinks.Add($r) }
    foreach ($r in $vks) { $r | Add-Member -NotePropertyName OvDomain -NotePropertyValue $src.Name -Force; $allVmks.Add($r) }
    Write-Log "Domain $($src.Name): $(@($ups | ForEach-Object { $_.Cluster } | Sort-Object -Unique).Count) cluster(s), $($ups.Count) vmnic(s), $($vks.Count) VMkernel adapter(s) from $upFile"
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

#endregion

#region --- Sites (same for every view) ---

$switchNames = @($allUplinks | Where-Object { $_.NeighborSwitch } | ForEach-Object { Get-SwitchName $_.NeighborSwitch } | Sort-Object -Unique)
$autoSite = if ($NoSiteAutoDetect) { @{} } else { Get-AutoSiteGlobal $allUplinks $switchNames }
$switchSite = @{}
$siteSources = @{}
foreach ($sn in $switchNames) {
    $site = Get-MappedSite @($sn); $srcText = "site map"
    if (-not $site -and $SiteRegex) {
        $m = [regex]::Match($sn, $SiteRegex)
        if ($m.Success) { $site = if ($m.Groups.Count -gt 1) { $m.Groups[1].Value } else { $m.Value } }
        $srcText = "switch name regex"
    }
    if (-not $site -and $autoSite.ContainsKey($sn)) { $site = $autoSite[$sn]; $srcText = "switch names, automatic" }
    $switchSite[$sn] = "$site"
    if ($site) { $siteSources[$srcText] = $true }
}
$hostSite = @{}
foreach ($hostGroup in @($allUplinks | Group-Object VMHost)) {
    $hn = $hostGroup.Name
    $site = Get-MappedSite @($hn, ($hn -split '\.')[0])
    if (-not $site) { $site = Get-Majority @($hostGroup.Group | Where-Object { $_.NeighborSwitch } | ForEach-Object { $switchSite[(Get-SwitchName $_.NeighborSwitch)] }) }
    if (-not $site) { $site = Get-Majority @($hostGroup.Group | ForEach-Object { $_.VsanFaultDomain }); if ($site) { $siteSources["vSAN fault domain"] = $true } }
    $hostSite[$hn] = "$site"
}
foreach ($sn in $switchNames) {
    if (-not $switchSite[$sn]) {
        $switchSite[$sn] = Get-Majority @($allUplinks | Where-Object { $_.NeighborSwitch -and (Get-SwitchName $_.NeighborSwitch) -eq $sn } | ForEach-Object { $hostSite[$_.VMHost] })
    }
}
$allSites = @($switchNames | ForEach-Object { $switchSite[$_] } | Where-Object { $_ } | Sort-Object -Unique)
Write-Log "Sites: $(if ($allSites.Count) { "$($allSites -join ', ') (from $(@($siteSources.Keys) -join ', '))" } else { 'none identified (one site)' })"

#endregion

#region --- Cluster and switch summaries ---

$clusterInfo = [System.Collections.Generic.List[object]]::new()
foreach ($src in $sources) {
    $domUplinks = @($allUplinks | Where-Object { $_.OvDomain -eq $src.Name })
    $domVmks = @($allVmks | Where-Object { $_.OvDomain -eq $src.Name })
    foreach ($clName in @($domUplinks | ForEach-Object { $_.Cluster } | Sort-Object -Unique)) {
        $cu = @($domUplinks | Where-Object { $_.Cluster -eq $clName })
        $cv = @($domVmks | Where-Object { $_.Cluster -eq $clName })
        $clHosts = @($cu | ForEach-Object { $_.VMHost } | Sort-Object -Unique)

        # Hosts per site
        $perSite = [ordered]@{}
        foreach ($hn in $clHosts) { $sk = $hostSite[$hn]; if (-not $perSite.Contains($sk)) { $perSite[$sk] = 0 }; $perSite[$sk]++ }
        $siteText = if ($perSite.Count -gt 1) { " · " + ((@($perSite.Keys) | ForEach-Object { "$(if ($_) { $_ } else { 'no site' }): $($perSite[$_])" }) -join ' · ') } elseif ($perSite.Count -eq 1 -and @($perSite.Keys)[0]) { " · site $(@($perSite.Keys)[0])" } else { "" }
        # Server vendor and model per site, ESXi versions
        $hostHw = @{}
        foreach ($hn in $clHosts) {
            $r0 = $cu | Where-Object { $_.VMHost -eq $hn } | Select-Object -First 1
            $hostHw[$hn] = [PSCustomObject]@{ Vendor = "$($r0.HostVendor)".Trim(); Model = "$($r0.HostModel)".Trim(); Esxi = "$($r0.EsxiVersion)".Trim() }
        }
        $siteHw = @{}
        foreach ($sk in @($perSite.Keys)) {
            $hs = @($clHosts | Where-Object { $hostSite[$_] -eq $sk })
            $vText = Get-Majority @($hs | ForEach-Object { $hostHw[$_].Vendor })
            $mText = Get-Majority @($hs | ForEach-Object { $hostHw[$_].Model })
            $siteHw[$sk] = [PSCustomObject]@{
                Vendor = (Get-Vendor "$vText $mText" 'Server'); VendorText = $vText; Model = $mText
                Mixed = (@($hs | ForEach-Object { "$($hostHw[$_].Vendor)|$($hostHw[$_].Model)" } | Sort-Object -Unique).Count -gt 1)
                Esxi = @($hs | ForEach-Object { $hostHw[$_].Esxi } | Where-Object { $_ } | Sort-Object -Unique)
            }
        }
        $fds = @($cu | ForEach-Object { $_.VsanFaultDomain } | Where-Object { $_ } | Sort-Object -Unique)
        $fdText = if ($fds.Count -gt 1 -and $perSite.Count -lt 2) { " · FD $($fds -join '/')" } else { "" }

        # vmnics per host ("4 x 10G"), most common layout
        $nicSigs = foreach ($hn in $clHosts) {
            $hostNics = @($cu | Where-Object { $_.VMHost -eq $hn -and $_.Vmnic -notlike 'vusb*' })
            (@($hostNics | Group-Object { [int]$_.SpeedMb } | Sort-Object { [int]$_.Name } -Descending | ForEach-Object { "$($_.Count) × $(Get-SpeedText ([int]$_.Name))" }) -join ' + ')
        }
        $nicText = Get-Majority @($nicSigs)
        $refIdx = [math]::Max(0, [array]::IndexOf(@($nicSigs), $nicText))
        $refHost = $clHosts[$refIdx]
        $nicSpeeds = @($cu | Where-Object { $_.VMHost -eq $refHost -and $_.Vmnic -notlike 'vusb*' } | Sort-Object { [int]($_.Vmnic -replace '\D', '') } |
            ForEach-Object { [PSCustomObject]@{ Nic = $_.Vmnic; Speed = [int]$_.SpeedMb; Up = ("$($_.LinkUp)" -eq 'True') } })
        if (@($nicSigs | Sort-Object -Unique).Count -gt 1) { $nicText += " (varies)" }
        $vdsNames = @($cu | Where-Object { $_.SwitchType -eq 'VDS' -and $_.Switch } | ForEach-Object { $_.Switch } | Sort-Object -Unique)
        $vssCount = @($cu | Where-Object { $_.SwitchType -ne 'VDS' -and $_.Switch } | ForEach-Object { $_.Switch } | Sort-Object -Unique).Count

        # Neighbor switches per VDS, for the checks
        $vdsSwitches = @{}
        foreach ($vds in $vdsNames) {
            $vdsSwitches[$vds] = @($cu | Where-Object { $_.Switch -eq $vds -and $_.NeighborSwitch } | ForEach-Object { Get-SwitchName $_.NeighborSwitch } | Sort-Object -Unique)
        }

        # VMkernel networks
        $bmcKeys = @{}
        foreach ($hg in @($cu | Group-Object { "$($_.VMHost)|$($_.Switch)" })) {
            if (@($hg.Group | Where-Object { $_.Vmnic -notlike 'vusb*' }).Count -eq 0) { $bmcKeys[$hg.Name] = $true }
        }
        $svcRows = foreach ($v in $cv) {
            $cats = Get-VmkCategory $v ($bmcKeys.ContainsKey("$($v.VMHost)|$($v.Switch)"))
            if ($cats[0] -eq 'local') { continue }
            [PSCustomObject]@{ Cat = $cats[0]; Cats = ($cats -join ','); Vlan = "$($v.Vlan)"; Subnet = (Get-SubnetText $v); Mtu = "$($v.Mtu)"; Switch = "$($v.Switch)"; PortGroup = "$($v.PortGroup)"; VMHost = $v.VMHost; Vmk = $v.Vmk }
        }
        $services = [System.Collections.Generic.List[object]]::new()
        foreach ($sg in @($svcRows | Where-Object { $_ } | Group-Object { "$($_.Cats)|$($_.Vlan)|$($_.Subnet)|$($_.Mtu)|$($_.Switch)" } | Sort-Object { $CatOrder.IndexOf($_.Group[0].Cat) }, { $_.Group[0].Vlan })) {
            $first = $sg.Group[0]
            $hostCount = @($sg.Group | ForEach-Object { $_.VMHost } | Sort-Object -Unique).Count
            $pgs = @($sg.Group | ForEach-Object { if ($_.PortGroup.StartsWith('(port ')) { 'distributed port' } else { $_.PortGroup } } | Sort-Object -Unique)
            $label = (@($first.Cats -split ',') | ForEach-Object { $Categories[$_].Label }) -join ' + '
            $vmkNames = @($sg.Group | ForEach-Object { $_.Vmk } | Sort-Object -Unique)
            $services.Add([PSCustomObject]@{
                Cat = $first.Cat; Label = $label; Vlan = $first.Vlan; Subnet = $first.Subnet; Mtu = $first.Mtu; Switch = $first.Switch
                PortGroups = ($pgs -join ', '); Hosts = $hostCount; Vmks = ($vmkNames -join ', ')
            })
        }

        # Links to the neighbor switches
        $links = [ordered]@{}
        foreach ($lg in @($cu | Where-Object { $_.NeighborSwitch } | Group-Object { Get-SwitchName $_.NeighborSwitch } | Sort-Object Name)) {
            $up = @($lg.Group | Where-Object { "$($_.LinkUp)" -eq 'True' -and [int]$_.SpeedMb -gt 0 })
            $bySpeed = @($up | Group-Object { [int]$_.SpeedMb } | Sort-Object { [int]$_.Name } -Descending)
            $top = if ($bySpeed.Count) { [int]$bySpeed[0].Name } else { 0 }
            $links[$lg.Name] = [PSCustomObject]@{
                Count = $lg.Count; Down = $lg.Count - $up.Count; TopSpeed = $top
                Label = $(if ($bySpeed.Count) { (@($bySpeed | ForEach-Object { "$($_.Count) × $(Get-SpeedText ([int]$_.Name))" }) -join ' + ') } else { "$($lg.Count) × down" })
                Hosts = @($lg.Group | ForEach-Object { $_.VMHost } | Sort-Object -Unique).Count
                Ports = @($lg.Group | ForEach-Object { $_.NeighborPort } | Where-Object { $_ } | Sort-Object -Unique)
            }
        }
        $noNb = @($cu | Where-Object { "$($_.LinkUp)" -eq 'True' -and -not $_.NeighborSwitch -and $_.Vmnic -notlike 'vusb*' -and $_.SwitchType -eq 'VDS' }).Count
        $unkVmks = @($svcRows | Where-Object { $_ -and $_.Cat -eq 'unk' })

        $safeCluster = $clName -replace '[\\/:*?"<>|]', '_'
        $lld = "$($src.Prefix)-$safeCluster-LLD.html"
        $clusterInfo.Add([PSCustomObject]@{
            Domain = $src.Name; Name = $clName; Hosts = $clHosts.Count; PerSite = $perSite; NicSpeeds = $nicSpeeds; SiteHw = $siteHw
            Line2 = "$($clHosts.Count) host(s)$siteText$fdText"
            Line3 = "$nicText per host · $($vdsNames.Count) VDS$(if ($vssCount) { " + $vssCount vSS" })"
            VdsNames = $vdsNames; VdsSwitches = $vdsSwitches; Services = $services.ToArray(); Links = $links
            NoNeighbor = $noNb; Unknown = $unkVmks
            Lld = $(if (Test-Path -Path $lld -PathType Leaf) { (Resolve-Path $lld).Path } else { "" })
        })
    }
}

$switchInfo = @{}
foreach ($sn in $switchNames) {
    $rows = @($allUplinks | Where-Object { $_.NeighborSwitch -and (Get-SwitchName $_.NeighborSwitch) -eq $sn })
    $ex = $rows | Where-Object { $_.CdpPlatform -or $_.NeighborMgmtAddress } | Select-Object -First 1
    if (-not $ex) { $ex = $rows[0] }
    $switchInfo[$sn] = [PSCustomObject]@{
        Platform = "$($ex.CdpPlatform)"; Mgmt = "$($ex.NeighborMgmtAddress)"; Mtu = "$($ex.CdpMtu)"; Source = "$($ex.NeighborSource)"
        Ports = @($rows | ForEach-Object { $_.NeighborPort } | Where-Object { $_ } | Sort-Object -Unique).Count
        Vendor = (Get-Vendor "$($ex.CdpPlatform) $($ex.CdpSoftwareVersion) $($ex.LldpSystemDescription)" 'Switch')
        Model = $(if ($ex.CdpPlatform) { "$($ex.CdpPlatform)" } else { Get-SwitchModel "$($ex.LldpSystemDescription)" })
        TopSpeed = [int](Get-Majority @($rows | Where-Object { "$($_.LinkUp)" -eq 'True' } | ForEach-Object { "$($_.SpeedMb)" }))
    }
}

#endregion

#region --- Shapes (one list of shapes, drawn by the HTML page and the draw.io writer) ---

function New-PRect {
    param([double]$X, [double]$Y, [double]$W, [double]$H, [double]$R, [string]$Fill, [string]$Stroke, [double]$Sw, [string]$Dash, [double]$Opacity = 1, [string]$Tip)
    $o = [ordered]@{ t = 'r'; x = [math]::Round($X, 1); y = [math]::Round($Y, 1); w = [math]::Round($W, 1); h = [math]::Round($H, 1); r = $R; f = $Fill; s = $Stroke; sw = $Sw }
    if ($Dash) { $o.da = $Dash }
    if ($Opacity -ne 1) { $o.op = $Opacity }
    if ($Tip) { $o.tip = $Tip }
    return $o
}

function New-PCircle {
    param([double]$X, [double]$Y, [double]$R, [string]$Fill, [string]$Stroke, [double]$Sw)
    return [ordered]@{ t = 'c'; x = [math]::Round($X, 1); y = [math]::Round($Y, 1); r = $R; f = $Fill; s = $Stroke; sw = $Sw }
}

function New-PText {
    param([double]$X, [double]$Y, [string]$Value, [double]$Size, [bool]$Bold, [string]$Color, [string]$Anchor, [string]$Tip, [switch]$Halo)
    $o = [ordered]@{ t = 't'; x = [math]::Round($X, 1); y = [math]::Round($Y, 1); v = $Value; z = $Size; b = $Bold; f = $Color; a = $Anchor }
    if ($Tip) { $o.tip = $Tip }
    if ($Halo) { $o.h = 1 }
    return $o
}

# ESXi server icon: header band, drive bays, vmnic ports colored by speed, "xN" badge
# when the icon stands for several hosts (stacked frames behind)
function Get-ServerShapes {
    param([double]$X, [double]$Y, [int]$Count, [object[]]$Nics, $Hw)
    $W = $OV_SRV_W; $H = $OV_SRV_H
    $band = '#0a2540'; $bandText = '#ffffff'; $title = 'ESXi'
    if ($Hw -and $Hw.Vendor) { $band = $Hw.Vendor.c; $bandText = $Hw.Vendor.tc; $title = $Hw.Vendor.n }
    $out = @()
    if ($Count -gt 1) {
        $out += New-PRect ($X + 10) ($Y - 10) $W $H 7 '#ffffff' '#a9bccf' 1.2
        $out += New-PRect ($X + 5) ($Y - 5) $W $H 7 '#ffffff' '#6f8aa6' 1.2
    }
    $out += New-PRect $X $Y $W $H 7 '#ffffff' '#0a2540' 1.6
    $out += New-PRect $X $Y $W 17 7 $band $band 1
    $out += New-PRect $X ($Y + 9) $W 8 0 $band $band 1
    $out += New-PText ($X + 9) ($Y + 13) $title 10.5 $true $bandText 'start'
    $out += New-PCircle ($X + $W - 11) ($Y + 8.5) 3 '#19c98f' '#ffffff' 0.8
    if ($title -ne 'ESXi') { $out += New-PText ($X + $W - 19) ($Y + 13) 'ESXi' 8.5 $true $bandText 'end' }
    if ($Hw -and $Hw.Model) {
        $m = "$($Hw.Model)" -replace '^ProLiant\s+', ''; if ($m.Length -gt 21) { $m = $m.Substring(0, 20) + '…' }
        $out += New-PText ($X + 9) ($Y + 31) $m 9.5 $true '#33506e' 'start'
    } else {
        for ($i = 0; $i -lt 4; $i++) { $out += New-PRect ($X + 9 + $i * 24.5) ($Y + 24) 20 8 2 '#d8e2ec' 'none' 0 }
    }
    $n = @($Nics).Count
    if ($n) {
        $pw = [math]::Min(14, ($W - 18 - ($n - 1) * 4) / $n); $px = $X + 9
        foreach ($nic in $Nics) {
            if ($nic.Up -and $nic.Speed -gt 0) { $out += New-PRect $px ($Y + 39) $pw 11 2 (Get-SpeedClass $nic.Speed).Color '#0a2540' 0.6 }
            else { $out += New-PRect $px ($Y + 39) $pw 11 2 '#ffffff' '#ff5c8a' 1.4 }
            $px += $pw + 4
        }
    }
    if ($Count -gt 1) {
        $out += New-PCircle ($X + $W - 2) ($Y + $H - 2) 16 '#0a2540' '#ffffff' 2.5
        $out += New-PText ($X + $W - 2) ($Y + $H + 2.5) "×$Count" $(if ($Count -ge 100) { 10 } else { 12.5 }) $true '#ffffff' 'middle'
    }
    return $out
}

# Switch icon: 1U box with two rows of ports, the used ones lit in the link speed color
function Get-SwitchShapes {
    param($Box)
    $si = $switchInfo[$Box.name]
    $body = '#0a2540'; $bodyText = '#ffffff'
    if ($si.Vendor) { $body = $si.Vendor.c; $bodyText = $si.Vendor.tc }
    $out = @(New-PRect $Box.x $Box.y $Box.w $Box.h 6 $body $body 1)
    $label = (@($(if ($si.Vendor) { $si.Vendor.n }), $si.Model) | Where-Object { $_ }) -join ' · '
    if ($label.Length -gt 30) { $label = $label.Substring(0, 29) + '…' }
    $out += New-PText ($Box.x + 10) ($Box.y + 13) $label 9.5 $true $bodyText 'start'
    $out += New-PRect ($Box.x + 5) ($Box.y + 18) ($Box.w - 10) ($Box.h - 23) 4 '#0a2540' 'none' 0
    $lit = [math]::Min(32, [int]$si.Ports)
    $col = (Get-SpeedClass $si.TopSpeed).Color
    for ($i = 0; $i -lt 32; $i++) {
        $px = $Box.x + 11 + ($i % 16) * 10.4
        $py = $Box.y + $(if ($i -lt 16) { 21 } else { 33 })
        $out += New-PRect $px $py 7 7 1 $(if ($i -lt $lit) { $col } else { '#2c4d70' }) 'none' 0
    }
    $ty = if ($Box.bottom) { $Box.y + $Box.h + 17 } else { $Box.y - 8 }
    $out += New-PText ($Box.x + $Box.w / 2) $ty $Box.name 12 $true '#0a2540' 'middle'
    return $out
}

# One pill per traffic type of a cluster; the VLAN, subnet and MTU are in the tooltip
function Get-ServicePills {
    param($Cluster)
    $abbr = @{ mgmt = 'MGMT'; vmotion = 'vMotion'; vsan = 'vSAN'; tep = 'NSX TEP'; vr = 'Replication'; ft = 'FT'; nvme = 'NVMe'; prov = 'Provisioning'; other = 'Other'; bmc = 'BMC' }
    $dark = @('vmotion', 'vsan', 'nvme', 'vr', 'other', 'prov')
    foreach ($cat in $CatOrder) {
        if ($cat -eq 'unk') { continue }
        $svc = @($Cluster.Services | Where-Object { $_.Cat -eq $cat })
        if (-not $svc.Count) { continue }
        $lines = $svc | ForEach-Object {
            $vlanText = if ($_.Vlan -in @('None', 'VLAN 0', '0', '')) { 'no VLAN' } else { $_.Vlan }
            "$vlanText · $(if ($_.Subnet) { $_.Subnet } else { 'no IP' }) · MTU $($_.Mtu) · $($_.Hosts)/$($Cluster.Hosts) hosts · $($_.Switch)"
        }
        $a = $abbr[$cat]
        [PSCustomObject]@{ abbr = $a; w = [math]::Round(16 + $a.Length * 6.8, 1); c = $Categories[$cat].Color; tc = $(if ($dark -contains $cat) { '#0a2540' } else { '#ffffff' }); tip = "$($Categories[$cat].Label)`n$($lines -join "`n")" }
    }
}

#endregion

#region --- View builder ---

function New-OverviewModel {
    param([object[]]$Doms, [string]$ViewTitle, [string]$Subtitle, [string]$PageFolder)

    $domNames = @($Doms | ForEach-Object { $_.Name })
    $cls = @($clusterInfo | Where-Object { $domNames -contains $_.Domain })
    $viewSwitches = @($cls | ForEach-Object { @($_.Links.Keys) } | Sort-Object -Unique)

    # Cluster cards: one server icon per site, stacked when it stands for several hosts
    $cards = [System.Collections.Generic.List[object]]::new()
    foreach ($c in $cls) {
        $nGroups = [math]::Max(1, $c.PerSite.Count)
        $cw = [math]::Max($OV_CARD_MINW, $nGroups * $OV_SRV_W + ($nGroups - 1) * $OV_SRV_G + 70)
        $pills = @(Get-ServicePills $c)
        $rowsN = 1; $rowW = 0
        foreach ($p in $pills) {
            if ($rowW -gt 0 -and $rowW + $p.w + 6 -gt $cw - 24) { $rowsN++; $rowW = 0 }
            $rowW += $p.w + 6
        }
        $cards.Add([ordered]@{ key = "$($c.Domain)|$($c.Name)"; c = $c; x = 0; y = 0; w = $cw; h = $OV_PILL_Y + $rowsN * 28 + 6; pills = $pills })
    }
    $maxCardH = ($cards | ForEach-Object { $_.h } | Measure-Object -Maximum).Maximum
    if (-not $maxCardH) { $maxCardH = 180 }
    foreach ($k in $cards) { $k.h = $maxCardH }

    # Domains, left to right
    $domainBoxes = [System.Collections.Generic.List[object]]::new()
    $domTop = 70 + $OV_SW_H + $OV_LINKS_H
    $cx = 0
    foreach ($d in $Doms) {
        $dc = @($cards | Where-Object { $_.c.Domain -eq $d.Name })
        $inner = ($dc | ForEach-Object { $_.w } | Measure-Object -Sum).Sum + [math]::Max(0, $dc.Count - 1) * $OV_CARD_G
        $dw = 2 * $OV_DOM_PAD + [math]::Max($OV_CARD_MINW, $inner)
        $typeTag = switch -Wildcard ("$($d.Type)") { 'MANAGEMENT' { 'MGMT' } '' { '' } default { "$($d.Type)" } }
        $tip = (@($d.Name, $d.Type, $(if ($d.VCenter) { "vCenter $($d.VCenter)" }), $d.Version) | Where-Object { $_ }) -join ' · '
        $domainBoxes.Add([ordered]@{ name = $d.Name; tag = $typeTag; tip = $tip; x = $cx; y = $domTop; w = $dw; h = $OV_DOM_HDR + $maxCardH + $OV_DOM_PAD })
        $kx = $cx + $OV_DOM_PAD
        foreach ($k in $dc) { $k.x = $kx; $k.y = $domTop + $OV_DOM_HDR; $kx += $k.w + $OV_CARD_G }
        $cx += $dw + $OV_DOM_G
    }
    $domsW = [math]::Max(0, $cx - $OV_DOM_G)
    $domBottom = $domTop + $OV_DOM_HDR + $maxCardH + $OV_DOM_PAD

    # Switch rows: with two sites, the second one below the domains
    $viewSites = @($viewSwitches | ForEach-Object { $switchSite[$_] } | Where-Object { $_ } | Sort-Object -Unique)
    $twoSites = ($viewSites.Count -eq 2)
    $bary = @{}
    foreach ($sn in $viewSwitches) {
        $sum = 0; $wsum = 0
        foreach ($k in $cards) { if ($k.c.Links.Contains($sn)) { $wgt = $k.c.Links[$sn].Count; $sum += ($k.x + $k.w / 2) * $wgt; $wsum += $wgt } }
        $bary[$sn] = if ($wsum) { $sum / $wsum } else { 0 }
    }
    $rowsDef = if ($twoSites) { @(@{ bottom = $false; sites = @($viewSites[0], '') }, @{ bottom = $true; sites = @($viewSites[1]) }) } else { @(@{ bottom = $false; sites = @($viewSites + '') }) }
    $swBoxes = [System.Collections.Generic.List[object]]::new()
    $siteBoxes = [System.Collections.Generic.List[object]]::new()
    $rowWidths = @()
    $rowItems = @()
    foreach ($rd in $rowsDef) {
        $groups = foreach ($s in $rd.sites) {
            $members = @($viewSwitches | Where-Object { $switchSite[$_] -eq $s } | Sort-Object { $bary[$_] }, { $_ })
            if ($members.Count) { [PSCustomObject]@{ Site = $s; Members = $members; B = (($members | ForEach-Object { $bary[$_] } | Measure-Object -Average).Average) } }
        }
        $groups = @($groups | Sort-Object B)
        $w = 0
        foreach ($g in $groups) { $w += $g.Members.Count * $OV_SW_W + ($g.Members.Count - 1) * $OV_SW_G }
        $w += [math]::Max(0, $groups.Count - 1) * $OV_SITE_G
        $rowWidths += $w
        $rowItems += , @{ def = $rd; groups = $groups; w = $w }
    }
    $contentW = [math]::Max([double]$domsW, [double]((($rowWidths + 0) | Measure-Object -Maximum).Maximum))
    $diagW = $contentW + 2 * $OV_MARGIN + 30
    $shiftDom = $OV_MARGIN + 15 + ($contentW - $domsW) / 2
    foreach ($d in $domainBoxes) { $d.x += $shiftDom }
    foreach ($k in $cards) { $k.x += $shiftDom }
    $bottomRowY = $domBottom + $OV_LINKS_H
    $siteIdx = 0
    $siteColor = @{}
    foreach ($s in $viewSites) { $siteColor[$s] = $siteIdx; $siteIdx++ }
    foreach ($ri in $rowItems) {
        $x = $OV_MARGIN + 15 + ($contentW - $ri.w) / 2
        $y = if ($ri.def.bottom) { $bottomRowY } else { 70 }
        foreach ($g in $ri.groups) {
            $gx = $x
            foreach ($sn in $g.Members) {
                $si = $switchInfo[$sn]
                $domsOf = @($cls | Where-Object { $_.Links.Contains($sn) } | ForEach-Object { $_.Domain } | Sort-Object -Unique)
                $swBoxes.Add([ordered]@{
                    name = $sn; x = $x; y = $y; w = $OV_SW_W; h = $OV_SW_H; bottom = $ri.def.bottom; doms = ($domsOf -join '|')
                    tip = "$sn$(if ($g.Site) { " · site $($g.Site)" })`n$((@($si.Platform, $si.Mgmt, $(if ($si.Mtu) { "MTU $($si.Mtu)" })) | Where-Object { $_ }) -join ' · ')`n$($si.Ports) port(s) to ESXi hosts ($($si.Source))`nDomains: $($domsOf -join ', ')"
                })
                $x += $OV_SW_W + $OV_SW_G
            }
            $x += $OV_SITE_G - $OV_SW_G
            $label = if ($g.Site) { "Site $($g.Site)" } else { "Site not identified" }
            $siteBoxes.Add([ordered]@{
                name = $label; i = $(if ($g.Site) { $siteColor[$g.Site] } else { 3 }); bottom = $ri.def.bottom
                x = $gx - 16; y = $(if ($ri.def.bottom) { $y - 12 } else { $y - 44 }); w = ($x - $OV_SITE_G) - $gx + 32; h = $OV_SW_H + 56
            })
        }
    }
    $diagH = if ($twoSites) { $bottomRowY + $OV_SW_H + 80 } else { $domBottom + 64 }

    # Links, with spread anchors on the cards and the switches
    $swOf = @{}; foreach ($s in $swBoxes) { $swOf[$s.name] = $s }
    $anchorCard = @{}; $anchorSw = @{}
    foreach ($k in $cards) {
        foreach ($side in @($false, $true)) {
            $targets = @(@($k.c.Links.Keys) | Where-Object { $swOf.ContainsKey($_) -and $swOf[$_].bottom -eq $side } | Sort-Object { $swOf[$_].x })
            for ($i = 0; $i -lt $targets.Count; $i++) { $anchorCard["$($k.key)>$($targets[$i])"] = $k.x + 24 + ($k.w - 48) * ($i + 0.5) / $targets.Count }
        }
    }
    foreach ($s in $swBoxes) {
        $from = @($cards | Where-Object { $_.c.Links.Contains($s.name) } | Sort-Object { $anchorCard["$($_.key)>$($s.name)"] })
        for ($i = 0; $i -lt $from.Count; $i++) { $anchorSw["$($from[$i].key)>$($s.name)"] = $s.x + 16 + ($s.w - 32) * ($i + 0.5) / $from.Count }
    }
    $linkObjs = [System.Collections.Generic.List[object]]::new()
    $speedsUsed = @{}
    foreach ($k in $cards) {
        $j = 0
        foreach ($sn in @(@($k.c.Links.Keys) | Sort-Object { $swOf[$_].x })) {
            if (-not $swOf.ContainsKey($sn)) { continue }
            $lk = $k.c.Links[$sn]; $s = $swOf[$sn]
            $spc = Get-SpeedClass $lk.TopSpeed
            $speedsUsed[$spc.Key] = $spc
            $wid = [math]::Round([math]::Min(7, 1.2 + [math]::Log10([math]::Max($lk.TopSpeed, 100) / 100) * 0.9 + [math]::Log($lk.Count, 2) * 0.55), 2)
            $ax = $anchorCard["$($k.key)>$sn"]; $bx = $anchorSw["$($k.key)>$sn"]
            if ($s.bottom) { $y1 = $k.y + $k.h; $y2 = $s.y; $ly = $domBottom + 18 + ($j % 2) * 14 } else { $y1 = $k.y; $y2 = $s.y + $s.h; $ly = $domTop - 10 - ($j % 2) * 14 }
            $linkObjs.Add([ordered]@{
                dom = $k.c.Domain; x1 = [math]::Round($ax, 1); y1 = $y1; x2 = [math]::Round($bx, 1); y2 = $y2; c = $spc.Color; w = $wid
                label = ($lk.Label -replace ' × ', '×'); down = $lk.Down; lx = [math]::Round($ax, 1); ly = $ly
                tip = "$($k.c.Name) ($($k.c.Domain)) <-> $sn`n$($lk.Count) vmnic(s) from $($lk.Hosts) host(s): $($lk.Label)$(if ($lk.Down) { ", $($lk.Down) down" })`nPorts: $(($lk.Ports | Select-Object -First 12) -join ', ')$(if ($lk.Ports.Count -gt 12) { ' ...' })"
            })
            $j++
        }
    }

    # Drawing items (shapes): sites, domains, switches, cluster cards
    $items = [System.Collections.Generic.List[object]]::new()
    $tint = @('#e6f0fb', '#f1e8fb', '#e5f5ee', '#fcefe2'); $edge = @('#3b78c4', '#8a4fd0', '#2f9a6c', '#c9792e')
    foreach ($s in $siteBoxes) {
        $ly = if ($s.bottom) { $s.y + $s.h - 10 } else { $s.y + 17 }
        $items.Add([ordered]@{ layer = 0; d = ''; tip = ''; href = ''; p = @(
            (New-PRect $s.x $s.y $s.w $s.h 14 $tint[$s.i % 4] $edge[$s.i % 4] 1.2 -Dash '6 4'),
            (New-PText ($s.x + 14) $ly $s.name 13 $true $edge[$s.i % 4] 'start')) })
    }
    foreach ($d in $domainBoxes) {
        $items.Add([ordered]@{ layer = 1; d = $d.name; tip = $d.tip; href = ''; p = @(New-PRect $d.x $d.y $d.w $d.h 14 '#ffffff' '#6f8aa6' 1.5 -Opacity 0.75) })
        $p = @(New-PText ($d.x + 18) ($d.y + 27) $d.name 17 $true '#0a2540' 'start' -Halo)
        if ($d.tag) {
            $tx = $d.x + 18 + $d.name.Length * 10 + 10; $tw = 14 + $d.tag.Length * 7.2
            $p += (New-PRect $tx ($d.y + 12) $tw 20 10 '#0a2540' 'none' 0)
            $p += (New-PText ($tx + $tw / 2) ($d.y + 26) $d.tag 10.5 $true '#ffffff' 'middle')
        }
        $items.Add([ordered]@{ layer = 2; d = $d.name; tip = $d.tip; href = ''; p = $p })
    }
    foreach ($s in $swBoxes) { $items.Add([ordered]@{ layer = 3; d = $s.doms; tip = $s.tip; href = ''; p = @(Get-SwitchShapes $s) }) }
    foreach ($k in $cards) {
        $c = $k.c
        $p = @((New-PRect $k.x $k.y $k.w $k.h 12 '#ffffff' '#0a2540' 1.5), (New-PText ($k.x + 14) ($k.y + 25) $c.Name 14.5 $true '#0a2540' 'start'))
        $href = if ($c.Lld) { Get-RelativeLink $PageFolder $c.Lld } else { "" }
        # Warning badge
        $warnTexts = @()
        $oneSw = @($c.VdsSwitches.Keys | Where-Object { @($c.VdsSwitches[$_]).Count -eq 1 })
        if ($oneSw.Count) { $warnTexts += "$($oneSw.Count) VDS cabled to one switch" }
        if (@($c.Unknown).Count) { $warnTexts += "$(@($c.Unknown).Count) VMkernel adapter(s) without service" }
        if ($c.NoNeighbor) { $warnTexts += "$($c.NoNeighbor) vmnic(s) up without CDP/LLDP neighbor" }
        $downCount = ($c.Links.Values | ForEach-Object { $_.Down } | Measure-Object -Sum).Sum
        if ($downCount) { $warnTexts += "$downCount vmnic(s) down" }
        $rx = $k.x + $k.w - 18
        if ($warnTexts.Count) {
            $p += (New-PCircle $rx ($k.y + 20) 11 '#c0264f' '#ffffff' 1.5)
            $p += (New-PText $rx ($k.y + 24.5) "$($warnTexts.Count)" 12 $true '#ffffff' 'middle')
            $rx -= 28
        }
        if ($href) { $p += (New-PText $rx ($k.y + 25) '↗' 15 $true '#0b62c4' 'middle') }
        # Servers, one per site
        $siteKeys = @($c.PerSite.Keys); if ($siteKeys.Count -eq 0) { $siteKeys = @('') }
        $total = $siteKeys.Count * $OV_SRV_W + ($siteKeys.Count - 1) * $OV_SRV_G
        $sx = $k.x + ($k.w - $total) / 2 - 4
        foreach ($sk in $siteKeys) {
            $p += @(Get-ServerShapes $sx ($k.y + $OV_SRV_Y) $c.PerSite[$sk] $c.NicSpeeds $c.SiteHw[$sk])
            if ($sk -or $siteKeys.Count -gt 1) {
                $p += (New-PText ($sx + $OV_SRV_W / 2) ($k.y + $OV_SRV_Y + $OV_SRV_H + 26) $(if ($sk) { $sk } else { 'no site' }) 11.5 $true '#4b6178' 'middle')
            }
            $sx += $OV_SRV_W + $OV_SRV_G
        }
        # Service pills, centered rows
        $rowsP = @(); $cur = @(); $rowW = 0
        foreach ($pl in $k.pills) {
            if ($cur.Count -and $rowW + $pl.w + 6 -gt $k.w - 24) { $rowsP += , $cur; $cur = @(); $rowW = 0 }
            $cur += $pl; $rowW += $pl.w + 6
        }
        if ($cur.Count) { $rowsP += , $cur }
        $py = $k.y + $OV_PILL_Y
        foreach ($row in $rowsP) {
            $rw = ($row | ForEach-Object { $_.w + 6 } | Measure-Object -Sum).Sum - 6
            $px = $k.x + ($k.w - $rw) / 2
            foreach ($pl in $row) {
                $p += (New-PRect $px $py $pl.w 21 10.5 $pl.c 'none' 0 -Tip $pl.tip)
                $p += (New-PText ($px + $pl.w / 2) ($py + 14.5) $pl.abbr 11 $true $pl.tc 'middle' -Tip $pl.tip)
                $px += $pl.w + 6
            }
            $py += 28
        }
        $hwLines = @($siteKeys | ForEach-Object { $hw = $c.SiteHw[$_]; if ($hw -and ($hw.VendorText -or $hw.Model)) { "$(if ($_) { "$_ : " })$($hw.VendorText) $($hw.Model)$(if ($hw.Mixed) { ' (mixed)' })$(if ($hw.Esxi.Count) { ' · ESXi ' + ($hw.Esxi -join ', ') })" } })
        $tip = "$($c.Name) · $($c.Domain)`n$($c.Line2)`n$($c.Line3)$(if ($hwLines.Count) { "`n" + ($hwLines -join "`n") })$(if ($warnTexts.Count) { "`n⚠ " + ($warnTexts -join "`n⚠ ") })$(if ($href) { "`nClick: open the LLD" })"
        $items.Add([ordered]@{ layer = 4; d = $c.Domain; tip = $tip; href = $href; p = $p })
    }

    #region Checks
    $findings = [System.Collections.Generic.List[object]]::new()
    $oneSwitch = @($cls | ForEach-Object { $c = $_; @($c.VdsSwitches.Keys | Where-Object { @($c.VdsSwitches[$_]).Count -eq 1 } | ForEach-Object { "$($c.Domain) / $($c.Name) / $_ -> $(@($c.VdsSwitches[$_])[0])" }) })
    if ($oneSwitch.Count) { $findings.Add([ordered]@{ level = 'warn'; title = "$($oneSwitch.Count) VDS cabled to one switch"; text = "$($oneSwitch -join '; '). A failure or an upgrade of that switch cuts the VDS." }) }
    else { $findings.Add([ordered]@{ level = 'ok'; title = 'Switch redundancy OK'; text = 'Every VDS with CDP/LLDP neighbors reaches at least two switches.' }) }

    # Same VLAN with two subnets on one physical switch
    $vlanUse = @{}
    foreach ($c in $cls) {
        foreach ($v in $c.Services) {
            if ($v.Vlan -notmatch '^VLAN (\d+)$' -or -not $v.Subnet -or $v.Subnet -in @('DHCP', 'link-local')) { continue }
            foreach ($sn in @($c.VdsSwitches[$v.Switch])) {
                if (-not $sn) { continue }
                $key = "$sn|$($v.Vlan)"
                if (-not $vlanUse.ContainsKey($key)) { $vlanUse[$key] = @{} }
                $vlanUse[$key][$v.Subnet] = "$($v.Subnet) ($($c.Domain) $($c.Name) $($v.Label))"
            }
        }
    }
    $vlanClash = @($vlanUse.Keys | Sort-Object | Where-Object { $vlanUse[$_].Count -gt 1 } | ForEach-Object { $p = $_ -split '\|'; "$($p[1]) on $($p[0]): $(@($vlanUse[$_].Values | Sort-Object) -join ' / ')" })
    if ($vlanClash.Count) { $findings.Add([ordered]@{ level = 'warn'; title = "$($vlanClash.Count) VLAN(s) with two subnets on one switch"; text = "$($vlanClash -join '; '). Same broadcast domain for two subnets: check that this is intended." }) }

    # MTU differences per service
    $mtuDiff = foreach ($cat in @('vmotion', 'vsan', 'tep')) {
        $vals = @($cls | ForEach-Object { $c = $_; $c.Services | Where-Object { $_.Cat -eq $cat -and $_.Mtu } | ForEach-Object { [PSCustomObject]@{ Mtu = $_.Mtu; Where = "$($c.Domain) $($c.Name)" } } })
        $byMtu = @($vals | Group-Object Mtu | Sort-Object { [int]$_.Name })
        if ($byMtu.Count -gt 1) { "$($Categories[$cat].Label): " + ((@($byMtu | ForEach-Object { "MTU $($_.Name) on $((@($_.Group | ForEach-Object { $_.Where } | Sort-Object -Unique)) -join ', ')" })) -join ' / ') }
    }
    if (@($mtuDiff).Count) { $findings.Add([ordered]@{ level = 'info'; title = 'MTU differs between clusters'; text = "$(@($mtuDiff) -join '; '). Fine if intended (e.g. a cluster on another fabric)." }) }

    if ($domNames.Count -gt 1) {
        $shared = @($viewSwitches | Where-Object { @($swOf[$_].doms -split '\|').Count -gt 1 } | ForEach-Object { "$_ ($($swOf[$_].doms -replace '\|', ', '))" })
        if ($shared.Count) { $findings.Add([ordered]@{ level = 'info'; title = "$($shared.Count) switch(es) shared by several domains"; text = "$($shared -join '; ')." }) }
    }
    $unkAll = @($cls | ForEach-Object { $c = $_; $_.Unknown | ForEach-Object { "$(($_.VMHost -split '\.')[0]) $($_.Vmk) ($($c.Name))" } })
    if ($unkAll.Count) { $findings.Add([ordered]@{ level = 'warn'; title = "$($unkAll.Count) VMkernel adapter(s) without service"; text = "$(($unkAll | Select-Object -First 12) -join ', ')$(if ($unkAll.Count -gt 12) { ', ...' }). No vSphere service and no NSX stack: leftover or manual adapter to check." }) }
    $noNbAll = ($cls | ForEach-Object { $_.NoNeighbor } | Measure-Object -Sum).Sum
    if ($noNbAll) { $findings.Add([ordered]@{ level = 'info'; title = "$noNbAll vmnic(s) without neighbor"; text = 'Up, on a VDS, with no CDP/LLDP neighbor: not drawn in this view. See the cluster LLD.' }) }
    $siteText = if ($viewSites.Count) { "$($viewSites.Count) site(s): $($viewSites -join ', ') (from $(@($siteSources.Keys) -join ', '))." } else { 'No site identified: use -SiteMap or -SiteRegex if the switches are on several sites.' }
    $findings.Add([ordered]@{ level = 'info'; title = 'Sites'; text = $siteText })
    #endregion

    $networks = foreach ($c in $cls) {
        foreach ($v in $c.Services) {
            [ordered]@{ d = $c.Domain; c = $c.Name; s = $v.Label; sw = $v.Switch; pg = $v.PortGroups; vl = $v.Vlan; sn = $v.Subnet; m = $v.Mtu; h = "$($v.Hosts)/$($c.Hosts)" }
        }
    }
    $switchTable = foreach ($s in $swBoxes) {
        $si = $switchInfo[$s.name]
        [ordered]@{ n = $s.name; v = $(if ($si.Vendor) { $si.Vendor.n } else { '' }); s = $switchSite[$s.name]; p = $si.Platform; m = $si.Mgmt; po = $si.Ports; d = ($s.doms -replace '\|', ', ')
            c = (@($cls | Where-Object { $_.Links.Contains($s.name) } | ForEach-Object { $_.Name }) -join ', ') }
    }
    $hardware = foreach ($c in $cls) {
        foreach ($sk in @($c.PerSite.Keys)) {
            $hw = $c.SiteHw[$sk]
            [ordered]@{ d = $c.Domain; c = $c.Name; s = $sk; h = $c.PerSite[$sk]; v = $hw.VendorText; m = "$($hw.Model)$(if ($hw.Mixed) { ' (mixed)' })"; e = ($hw.Esxi -join ', ') }
        }
    }
    $vendorLegend = @{}
    foreach ($c in $cls) { foreach ($hw in $c.SiteHw.Values) { if ($hw.Vendor) { $vendorLegend[$hw.Vendor.n] = $hw.Vendor.c } } }
    foreach ($s in $swBoxes) { $v = $switchInfo[$s.name].Vendor; if ($v) { $vendorLegend[$v.n] = $v.c } }
    $speedLegend = @($speedsUsed.Values | Sort-Object { @('1g', '10g', '25g', '50g', '100g', 'down').IndexOf($_.Key) } | ForEach-Object { [ordered]@{ c = $_.Color; l = $_.Label } })
    $svcLegend = @($CatOrder | Where-Object { $_ -ne 'unk' } | Where-Object { $k2 = $_; @($cls | Where-Object { @($_.Services | Where-Object { $_.Cat -eq $k2 }).Count }).Count } | ForEach-Object { [ordered]@{ c = $Categories[$_].Color; l = $Categories[$_].Label } })

    return [ordered]@{
        title = $ViewTitle; subtitle = $Subtitle; generated = (Get-Date -Format "yyyy-MM-dd HH:mm"); version = $ScriptVersion; year = (Get-Date).Year
        W = [math]::Round($diagW); H = [math]::Round($diagH)
        domains = @($domainBoxes | ForEach-Object { [ordered]@{ name = $_.name } }); items = $items.ToArray(); links = $linkObjs.ToArray()
        findings = $findings.ToArray(); networks = @($networks); switchTable = @($switchTable); hardware = @($hardware); vendors = @($vendorLegend.Keys | Sort-Object | ForEach-Object { [ordered]@{ l = $_; c = $vendorLegend[$_] } }); speeds = $speedLegend; services = $svcLegend
    }
}

#endregion

#region --- Writers ---

function Write-OverviewHtml {
    param($Model, [string]$Path)
    $json = ($Model | ConvertTo-Json -Depth 12 -Compress) -replace '</', '<\/'
    Write-Utf8File $Path ($HtmlTemplate.Replace('__MODEL__', $json).Replace('__TITLE__', (ConvertTo-XmlText $Model.title)))
}

function Write-OverviewDrawIo {
    param($Model, [string]$Path)
    $sb = [System.Text.StringBuilder]::new()
    $script:cid = 1
    $txt = 'text;html=1;strokeColor=none;fillColor=none;align=left;verticalAlign=middle;whiteSpace=wrap;fontFamily=Helvetica;'
    function Add-Box {
        param([string]$Value, [string]$Style, [double]$X, [double]$Y, [double]$W, [double]$H, [string]$Tip, [string]$Link)
        $script:cid++
        $extra = ""
        if ($Tip)  { $extra += " tooltip=`"$(ConvertTo-XmlText $Tip)`"" }
        if ($Link) { $extra += " link=`"$(ConvertTo-XmlText $Link)`"" }
        [void]$sb.Append("<object id=`"o$($script:cid)`" label=`"$(ConvertTo-XmlText $Value)`"$extra><mxCell style=`"$Style`" vertex=`"1`" parent=`"1`"><mxGeometry x=`"$X`" y=`"$Y`" width=`"$W`" height=`"$H`" as=`"geometry`"/></mxCell></object>")
    }
    function Add-Shape {
        param($S, [string]$Tip, [string]$Link)
        if ($S.tip) { $Tip = $S.tip }
        switch ($S.t) {
            'r' {
                $st = if ($S.r -gt 0) { "rounded=1;absoluteArcSize=1;arcSize=$([math]::Round($S.r * 2, 1));" } else { "rounded=0;" }
                $stroke = if ($S.s -eq 'none' -or -not $S.sw) { 'none' } else { $S.s }
                $st += "whiteSpace=wrap;html=1;fillColor=$($S.f);strokeColor=$stroke;strokeWidth=$($S.sw);"
                if ($S.da) { $st += "dashed=1;dashPattern=$($S.da);" }
                if ($S.op) { $st += "fillOpacity=$([int]($S.op * 100));" }
                Add-Box "" $st $S.x $S.y $S.w $S.h $Tip $Link
            }
            'c' {
                $stroke = if ($S.s -eq 'none' -or -not $S.sw) { 'none' } else { $S.s }
                Add-Box "" "shape=ellipse;perimeter=ellipsePerimeter;html=1;fillColor=$($S.f);strokeColor=$stroke;strokeWidth=$($S.sw);" ($S.x - $S.r) ($S.y - $S.r) (2 * $S.r) (2 * $S.r) $Tip $Link
            }
            default {
                $tw = [math]::Max(10, "$($S.v)".Length * $S.z * 0.62 + 6); $th = $S.z * 1.5
                $tx = switch ($S.a) { 'middle' { $S.x - $tw / 2 } 'end' { $S.x - $tw } default { $S.x } }
                $al = switch ($S.a) { 'middle' { 'center' } 'end' { 'right' } default { 'left' } }
                Add-Box $S.v "text;html=1;strokeColor=none;fillColor=none;align=$al;verticalAlign=middle;spacing=0;fontFamily=Helvetica;fontSize=$($S.z);fontColor=$($S.f);$(if ($S.b) { 'fontStyle=1;' })$(if ($S.h) { 'labelBackgroundColor=#ffffff;' })" $tx ($S.y - $S.z * 1.1) $tw $th $Tip $Link
            }
        }
    }
    function Add-Item {
        param($Item)
        $first = $true
        foreach ($shape in $Item.p) {
            if ($first) { Add-Shape $shape $Item.tip $Item.href; $first = $false } else { Add-Shape $shape "" $Item.href }
        }
    }
    foreach ($it in @($Model.items | Where-Object { $_.layer -lt 2 })) { Add-Item $it }
    foreach ($l in $Model.links) {
        $script:cid++
        $my = ($l.y1 + $l.y2) / 2
        $style = "endArrow=none;startArrow=none;html=1;curved=1;strokeWidth=$($l.w);strokeColor=$($l.c);fontSize=10;fontStyle=1;labelBackgroundColor=#ffffff;"
        $val = "$($l.label)$(if ($l.down) { " · $($l.down) down" })"
        [void]$sb.Append("<object id=`"o$($script:cid)`" label=`"$(ConvertTo-XmlText $val)`" tooltip=`"$(ConvertTo-XmlText $l.tip)`"><mxCell style=`"$style`" edge=`"1`" parent=`"1`"><mxGeometry x=`"0.8`" relative=`"1`" as=`"geometry`"><mxPoint x=`"$($l.x2)`" y=`"$($l.y2)`" as=`"sourcePoint`"/><mxPoint x=`"$($l.x1)`" y=`"$($l.y1)`" as=`"targetPoint`"/><Array as=`"points`"><mxPoint x=`"$($l.x2)`" y=`"$my`"/><mxPoint x=`"$($l.x1)`" y=`"$my`"/></Array></mxGeometry></mxCell></object>")
    }
    foreach ($it in @($Model.items | Where-Object { $_.layer -ge 2 })) { Add-Item $it }
    $ly = $Model.H + 10; $lx = 40
    Add-Box "<b>$(ConvertTo-XmlText $Model.title)</b> · $(ConvertTo-XmlText $Model.subtitle) · $($Model.generated) · New-VcfNetworkOverview $ScriptVersion · Made by valentin@vcollin.com · © $($Model.year) Valentin Collin" "$($txt)fontSize=12;fontColor=#0a2540;" $lx $ly 1300 22 "" ""
    Add-Box "Made by valentin@vcollin.com · © $($Model.year) Valentin Collin" "$($txt)align=right;fontSize=12;fontStyle=1;fontColor=#6f8aa6;" ($Model.W - 420) ($Model.H - 28) 400 20 "" ""
    $ly += 30
    foreach ($s in $Model.speeds) {
        $script:cid++
        [void]$sb.Append("<mxCell id=`"o$($script:cid)`" style=`"endArrow=none;html=1;strokeWidth=4;strokeColor=$($s.c);`" edge=`"1`" parent=`"1`"><mxGeometry relative=`"1`" as=`"geometry`"><mxPoint x=`"$lx`" y=`"$($ly + 10)`" as=`"sourcePoint`"/><mxPoint x=`"$($lx + 30)`" y=`"$($ly + 10)`" as=`"targetPoint`"/></mxGeometry></mxCell>")
        Add-Box $s.l "$($txt)fontSize=11;" ($lx + 36) $ly 100 20 "" ""
        $lx += 140
    }
    foreach ($s in $Model.services) {
        Add-Box "" "rounded=0;html=1;fillColor=$($s.c);strokeColor=none;" $lx ($ly + 4) 10 12 "" ""
        Add-Box $s.l "$($txt)fontSize=11;" ($lx + 16) $ly 110 20 "" ""
        $lx += 130
    }
    $xml = "<mxfile host=`"New-VcfNetworkOverview`" version=`"$ScriptVersion`"><diagram id=`"overview`" name=`"$(ConvertTo-XmlText $Model.title)`"><mxGraphModel dx=`"$($Model.W)`" dy=`"$($ly + 40)`" grid=`"0`" gridSize=`"10`" guides=`"1`" tooltips=`"1`" connect=`"0`" arrows=`"0`" fold=`"1`" page=`"0`" pageScale=`"1`" math=`"0`" shadow=`"0`"><root><mxCell id=`"0`"/><mxCell id=`"1`" parent=`"0`"/>$($sb.ToString())</root></mxGraphModel></diagram></mxfile>"
    Write-Utf8File $Path $xml
}

#endregion

#region --- Views ---

$written = [System.Collections.Generic.List[string]]::new()
$jobs = @()
if ($View -contains 'Global') {
    $sub = "$($sources.Count) domain(s) · $($clusterInfo.Count) cluster(s) · $($switchNames.Count) switch(es)"
    $jobs += , @{ View = 'Global'; Domain = ''; Doms = @($sources); Title = $Title; Sub = $sub; Folder = $OutputFolder; Base = (Join-Path $OutputFolder "VCF-Network-Overview") }
}
if ($View -contains 'Domain') {
    foreach ($src in $sources) {
        $folder = if ($src.IsRoot) { $OutputFolder } else { $src.Folder }
        $safe = $src.Name -replace '[\\/:*?"<>|]', '_'
        $info = (@($src.Type, $(if ($src.VCenter) { "vCenter $($src.VCenter)" })) | Where-Object { $_ }) -join ' · '
        $nCl = @($clusterInfo | Where-Object { $_.Domain -eq $src.Name }).Count
        $jobs += , @{ View = 'Domain'; Domain = $src.Name; Doms = @($src); Title = "Network overview - $($src.Name)"; Sub = "$(if ($info) { "$info · " })$nCl cluster(s)"; Folder = $folder; Base = (Join-Path $folder "$safe-Network-Overview") }
    }
}
foreach ($job in $jobs) {
    Write-Log "Building the $($job.View.ToLower()) view$(if ($job.Domain) { " of $($job.Domain)" })"
    $model = New-OverviewModel -Doms $job.Doms -ViewTitle $job.Title -Subtitle $job.Sub -PageFolder $job.Folder
    if ($job.View -eq 'Global') {
        foreach ($f in $model.findings) {
            $lvl = switch ($f.level) { 'warn' { 'WARN' } 'ok' { 'SUCCESS' } default { 'INFO' } }
            Write-Log "$($f.title): $($f.text)" $lvl
        }
    }
    $htmlPath = ""; $dioPath = ""
    if ($Format -contains 'Html')   { $htmlPath = "$($job.Base).html";   Write-OverviewHtml $model $htmlPath; $written.Add($htmlPath) }
    if ($Format -contains 'DrawIo') { $dioPath = "$($job.Base).drawio"; Write-OverviewDrawIo $model $dioPath; $written.Add($dioPath) }
    if ($PassThru) {
        [PSCustomObject]@{
            View = $job.View; Domain = $job.Domain; Html = $htmlPath; DrawIo = $dioPath
            Warnings = @($model.findings | Where-Object { $_.level -eq 'warn' }).Count
        }
    }
}
foreach ($f in $written) { Write-Log "Written: $f" "SUCCESS" }

#endregion

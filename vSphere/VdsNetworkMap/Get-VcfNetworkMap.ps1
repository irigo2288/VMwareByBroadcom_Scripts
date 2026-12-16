<#
.SYNOPSIS
    Maps the host networking of a whole VMware Cloud Foundation instance: asks SDDC Manager
    which vCenter runs each workload domain, collects the network configuration of every
    vCenter with Get-VdsNetworkMap.ps1, then draws the network LLD of every cluster with
    New-VdsLldDiagram.ps1 and the network overview of the whole instance and of each
    workload domain with New-VcfNetworkOverview.ps1. Writes an index page that links
    everything.

.DESCRIPTION
    Supported targets:
      - VCF 5.2.x : SDDC Manager 5.2, vCenter 8.0 U3 / ESXi 8.0 U3
      - VCF 9.x   : SDDC Manager 9.x, vCenter 9.x / ESXi 9.x

    Steps:
      1. SDDC Manager API: POST /v1/tokens (token), GET /v1/domains and GET /v1/vcenters
         -> workload domain name, type (MANAGEMENT / VI) and vCenter FQDN
      2. For each domain in scope (-DomainName, wildcards accepted):
           a. Connect-VIServer to its vCenter (-VCenterCredential, or the SDDC Manager
              credential when not given; on a failed login, asks for another credential,
              e.g. for an isolated workload domain with its own SSO, unless -NoPrompt)
           b. Get-VdsNetworkMap.ps1 on the whole vCenter -> <OutputFolder>\<domain>\<domain>-*.csv
           c. New-VdsLldDiagram.ps1 -> one HTML + one draw.io LLD per cluster
           d. Disconnect-VIServer
      Or, with -VCenterServer instead of -SddcManager: no SDDC Manager, steps a to d on each
      given vCenter (vCenter only mode).
      3. <OutputFolder>\domains.csv (domain, type, vCenter, version, folder), then
         New-VcfNetworkOverview.ps1 -> global overview (every domain, clusters, switches per
         site, aggregated links, VMkernel networks) and one overview per domain
      4. <OutputFolder>\index.html: overviews, domains, vCenters, clusters, number of warnings
         from the checks of each cluster, links to the LLD files. Opens offline in any browser.

    Read-only: nothing is changed in SDDC Manager, vCenter, the hosts or the switches.
    Get-VdsNetworkMap.ps1, New-VdsLldDiagram.ps1 and New-VcfNetworkOverview.ps1 must be in
    the same folder as this script.

.PARAMETER SddcManager
    FQDN of SDDC Manager.

.PARAMETER VCenterServer
    vCenter only mode: one or more vCenter FQDNs, no SDDC Manager (non-VCF vSphere, or
    SDDC Manager not reachable). Each vCenter gets its own folder and section in the index.

.PARAMETER SddcCredential
    SDDC Manager account (e.g. administrator@vsphere.local, any role can read domains).
    Prompted for when not given.

.PARAMETER VCenterCredential
    vCenter account used for every vCenter (read-only role is enough). Default: the
    SDDC Manager credential, or prompted for in vCenter only mode.

.PARAMETER DomainName
    Workload domains to process (wildcards accepted). Default: every domain.

.PARAMETER OutputFolder
    Output folder. Default: .\VcfNetworkMap-<yyyyMMdd-HHmmss>. Created if missing.

.PARAMETER SiteMap
    Passed to New-VdsLldDiagram.ps1 (CSV file: Name;Site).

.PARAMETER SiteRegex
    Passed to New-VdsLldDiagram.ps1 (regex on the switch name, first group = site).

.PARAMETER NoSiteAutoDetect
    Passed to New-VdsLldDiagram.ps1.

.PARAMETER MaxHostsPerSite
    Passed to New-VdsLldDiagram.ps1. Default 4.

.PARAMETER Format
    Passed to New-VdsLldDiagram.ps1 and New-VcfNetworkOverview.ps1: Html, DrawIo or both
    (default).

.PARAMETER NoDiagram
    Collect the CSV reports only: no LLD and no overview.

.PARAMETER NoPrompt
    Never ask for a credential: a vCenter whose login fails is skipped (scheduled tasks).

.PARAMETER SkipCertificateCheck
    Accept untrusted certificates (SDDC Manager API and vCenter). Lab use.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local

    Every workload domain. Credentials are prompted for.

.EXAMPLE
    $cred = Get-Credential administrator@vsphere.local
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $cred -DomainName "wld*" -OutputFolder C:\Reports\VCF

    Workload domains whose name starts with "wld", same account for SDDC Manager and vCenter.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $sddc -VCenterCredential $ro -MaxHostsPerSite 0 -SiteRegex '^SW-([^_]+)_'

    Read-only vCenter account, every host drawn, site taken from the switch names.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -VCenterServer vc01.example.local, vc02.example.local -VCenterCredential $ro

    vCenter only mode: no SDDC Manager, same index and LLD output.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $cred -NoPrompt -NoDiagram -OutputFolder D:\Reports\VCF

    Scheduled collection: CSV only, no interactive prompt.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.1.1
    Changelog:
      1.1.1 (2026-12-16) - Signature "Made by valentin@vcollin.com" and copyright in the index footer.
      1.1.0 (2026-12-16) - Network overview: global view and one view per workload domain
                           (New-VcfNetworkOverview.ps1), domains.csv, links in index.html.
      1.0.0 (2026-12-16) - First version: SDDC Manager domains / vCenters (or -VCenterServer
                           without SDDC Manager), collection with Get-VdsNetworkMap.ps1 per
                           vCenter, LLD per cluster with New-VdsLldDiagram.ps1, index page.

    Requires PowerCLI (VCF.PowerCLI or VMware.PowerCLI), Windows PowerShell 5.1 or PowerShell 7+.
    Requires Get-VdsNetworkMap.ps1 1.1.0+, New-VdsLldDiagram.ps1 1.0.1+ and
    New-VcfNetworkOverview.ps1 1.0.0+ in the same folder.
#>

[CmdletBinding(DefaultParameterSetName = 'Sddc')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Sddc')]
    [string]$SddcManager,

    [Parameter(Mandatory = $false, ParameterSetName = 'Sddc')]
    [System.Management.Automation.PSCredential]$SddcCredential,

    [Parameter(Mandatory = $true, ParameterSetName = 'VCenter')]
    [string[]]$VCenterServer,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.PSCredential]$VCenterCredential,

    [Parameter(Mandatory = $false, ParameterSetName = 'Sddc')]
    [string[]]$DomainName,

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder = ".\VcfNetworkMap-$(Get-Date -Format 'yyyyMMdd-HHmmss')",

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
    [switch]$NoDiagram,

    [Parameter(Mandatory = $false)]
    [switch]$NoPrompt,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCertificateCheck
)

$ScriptVersion = "1.1.1"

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

function ConvertTo-HtmlText {
    param([string]$Text)
    return [System.Net.WebUtility]::HtmlEncode("$Text")
}

# SDDC Manager REST call. PowerShell 7 has -SkipCertificateCheck; Windows PowerShell 5.1
# uses a certificate policy set once below.
function Invoke-SddcApi {
    param([string]$Method = "GET", [string]$Path, $Body, [string]$Token)
    $params = @{
        Method      = $Method
        Uri         = "https://$SddcManager$Path"
        ContentType = "application/json"
        ErrorAction = "Stop"
    }
    if ($Token) { $params.Headers = @{ Authorization = "Bearer $Token" } }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 5) }
    if ($SkipCertificateCheck -and $PSVersionTable.PSVersion.Major -ge 6) { $params.SkipCertificateCheck = $true }
    return Invoke-RestMethod @params
}

#endregion

#region --- Checks ---

$collector = Join-Path $PSScriptRoot "Get-VdsNetworkMap.ps1"
$drawer    = Join-Path $PSScriptRoot "New-VdsLldDiagram.ps1"
$overviewScript = Join-Path $PSScriptRoot "New-VcfNetworkOverview.ps1"
foreach ($s in @($collector) + $(if (-not $NoDiagram) { @($drawer, $overviewScript) } else { @() })) {
    if (-not (Test-Path -Path $s -PathType Leaf)) {
        Write-Log "Script not found next to this one: $s" "ERROR"
        exit 1
    }
}
if (-not (Get-Command Connect-VIServer -ErrorAction SilentlyContinue)) {
    Write-Log "PowerCLI not found: Install-Module VCF.PowerCLI (or VMware.PowerCLI)." "ERROR"
    exit 1
}

if ($SkipCertificateCheck) {
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        if (-not ("TrustAllCertsPolicy" -as [type])) {
            Add-Type -TypeDefinition @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
}
"@
        }
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    }
    Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false | Out-Null
}

$sddcMode = ($PSCmdlet.ParameterSetName -eq 'Sddc')
if ($sddcMode -and -not $SddcCredential) {
    if ($NoPrompt) {
        Write-Log "-SddcCredential is required with -NoPrompt." "ERROR"
        exit 1
    }
    $SddcCredential = Get-Credential -Message "SDDC Manager account ($SddcManager)"
    if (-not $SddcCredential) { exit 1 }
}
if (-not $VCenterCredential) {
    if ($sddcMode) { $VCenterCredential = $SddcCredential }
    elseif ($NoPrompt) {
        Write-Log "-VCenterCredential is required with -NoPrompt." "ERROR"
        exit 1
    } else {
        $VCenterCredential = Get-Credential -Message "vCenter account ($($VCenterServer -join ', '))"
        if (-not $VCenterCredential) { exit 1 }
    }
}

if (-not (Test-Path -Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
$OutputFolder = (Resolve-Path $OutputFolder).Path

#endregion

#region --- Targets: SDDC Manager domains and vCenters, or the given vCenters ---

$targets = [System.Collections.Generic.List[object]]::new()
if (-not $sddcMode) {
    # vCenter only: no SDDC Manager, one entry per vCenter
    foreach ($v in $VCenterServer) {
        $targets.Add([PSCustomObject]@{ Domain = ($v -split '\.')[0]; Type = "vCenter"; Status = ""; VCenter = $v; Version = "" })
    }
} else {
Write-Log "Connecting to SDDC Manager: $SddcManager"
try {
    $tokenResp = Invoke-SddcApi -Method POST -Path "/v1/tokens" -Body @{
        username = $SddcCredential.UserName
        password = $SddcCredential.GetNetworkCredential().Password
    }
    $token = $tokenResp.accessToken
    if (-not $token) { throw "no access token in the answer" }
    $domains  = @((Invoke-SddcApi -Path "/v1/domains"  -Token $token).elements)
    $vcenters = @((Invoke-SddcApi -Path "/v1/vcenters" -Token $token).elements)
} catch {
    Write-Log "SDDC Manager API error: $_" "ERROR"
    exit 1
}
Write-Log "$($domains.Count) workload domain(s), $($vcenters.Count) vCenter(s) in SDDC Manager" "SUCCESS"

foreach ($d in ($domains | Sort-Object @{ Expression = { if ($_.type -eq 'MANAGEMENT') { 0 } else { 1 } } }, name)) {
    if ($DomainName -and -not @($DomainName | Where-Object { $d.name -like $_ }).Count) { continue }
    $vc = $vcenters | Where-Object { $_.domain.id -eq $d.id } | Select-Object -First 1
    if (-not $vc -and $d.vcenters) { $vc = [PSCustomObject]@{ fqdn = @($d.vcenters)[0].fqdn; version = "" } }
    if (-not $vc) {
        Write-Log "Domain $($d.name): no vCenter found, skipped." "WARN"
        continue
    }
    $targets.Add([PSCustomObject]@{ Domain = $d.name; Type = $d.type; Status = $d.status; VCenter = $vc.fqdn; Version = $vc.version })
}
}
if ($targets.Count -eq 0) {
    Write-Log "Nothing in scope (check -DomainName)." "WARN"
    exit 0
}
$targets | Format-Table Domain, Type, VCenter, Version -AutoSize | Out-String | Write-Host

#endregion

#region --- Per vCenter: collect and draw ---

$results = [System.Collections.Generic.List[object]]::new()
foreach ($t in $targets) {
    Write-Log "===== Domain $($t.Domain) ($($t.Type)) - vCenter $($t.VCenter) =====" "SUCCESS"
    $safe = $t.Domain -replace '[\\/:*?"<>|]', '_'
    $domFolder = Join-Path $OutputFolder $safe
    $entry = [PSCustomObject]@{ Domain = $t.Domain; Type = $t.Type; VCenter = $t.VCenter; Version = $t.Version; Status = ""; Clusters = @(); Csv = ""; Folder = $safe; Overview = $null }
    $results.Add($entry)

    # Connect (a second credential is asked once if the first one fails)
    $server = $null
    $cred = $VCenterCredential
    for ($attempt = 1; $attempt -le 2 -and -not $server; $attempt++) {
        try {
            $server = Connect-VIServer -Server $t.VCenter -Credential $cred -ErrorAction Stop
        } catch {
            Write-Log "$($t.VCenter): login failed with $($cred.UserName): $($_.Exception.Message)" "WARN"
            if ($NoPrompt -or $attempt -eq 2) { break }
            $cred = Get-Credential -Message "vCenter account for $($t.VCenter) (domain $($t.Domain))"
            if (-not $cred) { break }
        }
    }
    if ($server -and -not $entry.Version) { $entry.Version = "$($server.Version)" }
    if (-not $server) {
        $entry.Status = "vCenter login failed"
        Write-Log "$($t.VCenter): skipped." "ERROR"
        continue
    }

    try {
        if (-not (Test-Path $domFolder)) { New-Item -ItemType Directory -Path $domFolder -Force | Out-Null }
        & $collector -vCenterServer $t.VCenter -OutputFolder $domFolder -FilePrefix $safe
        $prefix = Join-Path $domFolder $safe
        if (-not (Test-Path "$prefix-Uplinks.csv")) {
            $entry.Status = "no network data collected"
            Write-Log "$($t.VCenter): no Uplinks report written." "ERROR"
            continue
        }
        $entry.Csv = $prefix
        $entry.Status = "collected"

        if (-not $NoDiagram) {
            $lld = @{ InputPath = $prefix; OutputFolder = $domFolder; Format = $Format; MaxHostsPerSite = $MaxHostsPerSite; PassThru = $true }
            if ($SiteMap)          { $lld.SiteMap = $SiteMap }
            if ($SiteRegex)        { $lld.SiteRegex = $SiteRegex }
            if ($NoSiteAutoDetect) { $lld.NoSiteAutoDetect = $true }
            $entry.Clusters = @(& $drawer @lld)
            $entry.Status = "collected, $($entry.Clusters.Count) cluster diagram(s)"
        }
    } catch {
        $entry.Status = "error: $($_.Exception.Message)"
        Write-Log "$($t.VCenter): $_" "ERROR"
    } finally {
        Disconnect-VIServer -Server $server -Confirm:$false -ErrorAction SilentlyContinue
    }
}

#endregion

#region --- Network overview (global and per domain) ---

$globalOverview = $null
$collected = @($results | Where-Object { $_.Csv })
if ($collected.Count) {
    $collected | Select-Object Domain, Type, VCenter, Version, Folder |
        Export-Csv -Path (Join-Path $OutputFolder "domains.csv") -NoTypeInformation -Delimiter ';' -Encoding UTF8
}
if (-not $NoDiagram -and $collected.Count) {
    Write-Log "===== Network overview =====" "SUCCESS"
    $ovArgs = @{ InputPath = $OutputFolder; OutputFolder = $OutputFolder; Format = $Format; PassThru = $true; DomainName = @($collected | ForEach-Object { $_.Domain }) }
    if ($SiteMap)          { $ovArgs.SiteMap = $SiteMap }
    if ($SiteRegex)        { $ovArgs.SiteRegex = $SiteRegex }
    if ($NoSiteAutoDetect) { $ovArgs.NoSiteAutoDetect = $true }
    try {
        $overviews = @(& $overviewScript @ovArgs)
        $globalOverview = $overviews | Where-Object { $_.View -eq 'Global' } | Select-Object -First 1
        foreach ($r in $collected) { $r.Overview = $overviews | Where-Object { $_.View -eq 'Domain' -and $_.Domain -eq $r.Domain } | Select-Object -First 1 }
    } catch {
        Write-Log "Network overview: $_" "ERROR"
    }
}

#endregion

#region --- Index page ---

$rel = {
    param([string]$Path)
    if (-not $Path) { return "" }
    return ($Path.Substring($OutputFolder.Length).TrimStart('\', '/') -replace '\\', '/')
}
$rows = foreach ($r in $results) {
    $clusterRows = if (@($r.Clusters).Count) {
        (@($r.Clusters) | ForEach-Object {
            $links = @()
            if ($_.Html)   { $links += "<a href=`"$(ConvertTo-HtmlText (& $rel $_.Html))`">HTML</a>" }
            if ($_.DrawIo) { $links += "<a href=`"$(ConvertTo-HtmlText (& $rel $_.DrawIo))`">draw.io</a>" }
            $warn = if ($_.Warnings -gt 0) { "<span class=`"w`">$($_.Warnings) warning(s)</span><small>$(ConvertTo-HtmlText ($_.Findings -join ' · '))</small>" } else { "<span class=`"ok`">no warning</span>" }
            "<tr><td>$(ConvertTo-HtmlText $_.Cluster)</td><td>$($_.Hosts)</td><td>$(ConvertTo-HtmlText $_.Sites)</td><td>$warn</td><td>$($links -join ' · ')</td></tr>"
        }) -join ''
    } else { "<tr><td colspan=`"5`">$(ConvertTo-HtmlText $r.Status)</td></tr>" }
    $csv = if ($r.Csv) { " · <a href=`"$(ConvertTo-HtmlText (& $rel "$($r.Csv)-Uplinks.csv"))`">CSV</a>" } else { "" }
    if ($r.Overview) {
        $ovLinks = @()
        if ($r.Overview.Html)   { $ovLinks += "<a href=`"$(ConvertTo-HtmlText (& $rel $r.Overview.Html))`">overview</a>" }
        if ($r.Overview.DrawIo) { $ovLinks += "<a href=`"$(ConvertTo-HtmlText (& $rel $r.Overview.DrawIo))`">overview draw.io</a>" }
        if ($ovLinks.Count) { $csv += " · " + ($ovLinks -join ' · ') }
    }
    "<section><h2>$(ConvertTo-HtmlText $r.Domain) <small>$(ConvertTo-HtmlText $r.Type)</small></h2><p>vCenter $(ConvertTo-HtmlText $r.VCenter) $(ConvertTo-HtmlText $r.Version) · $(ConvertTo-HtmlText $r.Status)$csv</p><table><thead><tr><th>Cluster</th><th>Hosts</th><th>Sites</th><th>Checks</th><th>LLD</th></tr></thead><tbody>$clusterRows</tbody></table></section>"
}
$globalBlock = ""
if ($globalOverview) {
    $gl = @()
    if ($globalOverview.Html)   { $gl += "<a href=`"$(ConvertTo-HtmlText (& $rel $globalOverview.Html))`">HTML</a>" }
    if ($globalOverview.DrawIo) { $gl += "<a href=`"$(ConvertTo-HtmlText (& $rel $globalOverview.DrawIo))`">draw.io</a>" }
    $gw = if ($globalOverview.Warnings) { " · <span class=`"w`">$($globalOverview.Warnings) cross-domain warning(s)</span>" } else { "" }
    $globalBlock = "<section><h2>Network overview <small>every domain on one page</small></h2><p>$($gl -join ' · ')$gw</p></section>"
}
$sourceName = if ($sddcMode) { $SddcManager } else { $VCenterServer -join ', ' }
$sourceText = if ($sddcMode) { "SDDC Manager $SddcManager" } else { "vCenter $($VCenterServer -join ', ')" }
$index = @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>VCF network map - $(ConvertTo-HtmlText $sourceName)</title>
<style>
body{margin:0;font:15px/1.5 "Segoe UI",system-ui,sans-serif;color:#0a2540;background:#fff}
header{background:#0a2540;color:#fff;padding:22px 28px}h1{font-weight:300;font-size:32px;margin:0 0 4px}header p{margin:0;color:#c9e4f7}
main{padding:10px 28px 40px;max-width:1200px}section{margin:26px 0}h2{font-size:22px;margin:0 0 2px}h2 small{font-size:13px;color:#4b6178;font-weight:400}
p{margin:0 0 10px;color:#4b6178}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:7px 10px;border-bottom:1px solid #d8e2ec;vertical-align:top}th{color:#4b6178;font-weight:600}
a{color:#0b62c4}.w{color:#c0264f;font-weight:600}.ok{color:#178a5a}small{display:block;color:#4b6178}
footer{color:#4b6178;font-size:12px;padding:0 28px 30px}
</style></head><body>
<header><h1>VCF network map</h1><p>$(ConvertTo-HtmlText $sourceText) · $($results.Count) $(if ($sddcMode) { 'workload domain(s)' } else { 'vCenter(s)' }) · generated $(Get-Date -Format 'yyyy-MM-dd HH:mm')</p></header>
<main>$globalBlock$($rows -join "`n")</main>
<footer>Get-VcfNetworkMap $ScriptVersion · Made by <a href="mailto:valentin@vcollin.com">valentin@vcollin.com</a> · &copy; $((Get-Date).Year) Valentin Collin</footer>
</body></html>
"@
$indexPath = Join-Path $OutputFolder "index.html"
[System.IO.File]::WriteAllText($indexPath, $index, (New-Object System.Text.UTF8Encoding($false)))

#endregion

#region --- Summary ---

Write-Log "===== SUMMARY =====" "SUCCESS"
foreach ($r in $results) {
    $lvl = if ($r.Status -like "collected*") { "SUCCESS" } else { "ERROR" }
    $warn = (@($r.Clusters) | Measure-Object -Property Warnings -Sum).Sum
    Write-Log "$($r.Domain) ($($r.VCenter)): $($r.Status)$(if ($warn) { ", $warn warning(s)" })" $lvl
}
Write-Log "Index: $indexPath" "SUCCESS"
if ($globalOverview -and $globalOverview.Html) { Write-Log "Overview: $($globalOverview.Html)" "SUCCESS" }

#endregion

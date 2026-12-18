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
      0. VCF 9.1+ single sign-on (optional, -VcfApiToken): the VCF SSO API token is exchanged
         once at VCF Identity Broker for a bearer token, used for VCF Operations and for every
         vCenter of the instance: no separate login per component (see VCF SSO below)
      1. Inventory, one of:
           -SddcManager (VCF 5.2 / 9.x): SDDC Manager API, POST /v1/tokens (own credential:
              SDDC Manager is not part of VCF SSO), GET /v1/domains and GET /v1/vcenters
           -VcfOperations (VCF 9.1+, with VCF SSO): VCF Operations API, GET /suite-api/api/adapters,
              then GET /suite-api/api/integrations/vcf/<id>/domains (+ domain details)
              -> workload domain name, type and vCenter. Without a readable VCF integration,
              one entry per vCenter adapter of VCF Operations. The raw answers are saved in
              <OutputFolder>\ops-discovery for troubleshooting.
         -> workload domain name, type (MANAGEMENT / VI) and vCenter FQDN
      2. For each domain in scope (-DomainName, wildcards accepted):
           a. Connect-VIServer to its vCenter (-VCenterCredential, or the SDDC Manager
              credential when not given; on a failed login, asks for another credential,
              e.g. for an isolated workload domain with its own SSO, unless -NoPrompt)
           b. Get-VdsNetworkMap.ps1 on the whole vCenter -> <OutputFolder>\<domain>\<domain>-*.csv
           c. New-VdsLldDiagram.ps1 -> one HTML + one draw.io LLD per cluster
           d. vSAN (unless -NoVsan): Get-VsanClusterMap.ps1 + New-VsanLldDiagram.ps1 from
              ..\VsanLld -> one vSAN LLD (HTML + draw.io) per vSAN cluster. Domains without
              vSAN are simply listed as "no vSAN cluster"
           e. Disconnect-VIServer
      Or, with -VCenterServer instead of -SddcManager: no SDDC Manager, steps a to d on each
      given vCenter (vCenter only mode).
      3. <OutputFolder>\domains.csv (domain, type, vCenter, version, folder), then
         New-VcfNetworkOverview.ps1 -> global overview (every domain, clusters, switches per
         site, aggregated links, VMkernel networks) and one overview per domain
      4. <OutputFolder>\index.html: overviews, domains, vCenters, clusters, number of warnings
         from the checks of each cluster, links to the LLD files. Opens offline in any browser.

    VCF SSO (VCF 9.1+, VMware Identity Broker):
      - In the VCF console (VCF Operations > Fleet Management > Identity & Access, or the
        API Access page of a VCF component), create an API client with a role that can read
        the inventory, then "Generate API Token". The token lives 30 to 180 days.
      - Pass it with -VcfApiToken (SecureString) and give the Identity Broker FQDN with
        -IdentityBroker. The script exchanges it for a bearer token:
          POST https://<IdentityBroker>/acs/t/<tenant>/token
               grant_type=urn:custom:vcf:params:oauth:grant-type:api-token, api_token=<token>
        and uses it for VCF Operations (Authorization: Bearer). SDDC Manager does not accept
        it (not part of VCF SSO): use -VcfOperations on VCF 9.1. vCenter logins use the PowerCLI
        9.1 VCF SSO support: New-VcfOAuthSecurityContext + Connect-VIServer
        -VcfOAuthSecurityContext (or Connect-VIServer -VcfApiToken without -IdentityBroker,
        PowerCLI then finds the VCF SSO instance of the vCenter).
      - A vCenter that refuses the token (e.g. a workload domain with its own SSO) falls back
        to -VCenterCredential, or a prompt unless -NoPrompt.
      Needs VCF.PowerCLI 9.1+ (module VMware.Vcf.Sso) for the vCenter part.

    Read-only: nothing is changed in SDDC Manager, vCenter, the hosts or the switches.
    Get-VdsNetworkMap.ps1, New-VdsLldDiagram.ps1 and New-VcfNetworkOverview.ps1 must be in
    the same folder as this script.

.PARAMETER SddcManager
    FQDN of SDDC Manager.

.PARAMETER VCenterServer
    vCenter only mode: one or more vCenter FQDNs, no SDDC Manager (non-VCF vSphere, or
    SDDC Manager not reachable). Each vCenter gets its own folder and section in the index.

.PARAMETER VcfOperations
    VCF 9.1+: FQDN of VCF Operations, read for the workload domains and their vCenter instead
    of SDDC Manager. With -VcfApiToken and -IdentityBroker (VCF SSO), or -OpsCredential.

.PARAMETER OpsCredential
    VCF Operations account (local, e.g. admin), when -VcfApiToken is not used.

.PARAMETER SddcCredential
    SDDC Manager account (e.g. administrator@vsphere.local, any role can read domains).
    Prompted for when not given.

.PARAMETER VCenterCredential
    vCenter account used for every vCenter (read-only role is enough). Default: the
    SDDC Manager credential, or prompted for in vCenter only mode.

.PARAMETER VcfApiToken
    VCF 9.1+ single sign-on: VCF SSO API token (refresh token of an API client), as a
    SecureString (Read-Host -AsSecureString, or ConvertTo-SecureString from a vault). Used
    for VCF Operations (-VcfOperations) and every vCenter; a vCenter credential is only asked
    for a vCenter that refuses it. Not accepted by SDDC Manager.

.PARAMETER IdentityBroker
    FQDN of the VCF Identity Broker (VCF SSO) instance: the embedded one in the management
    vCenter, or the appliance. Required with -VcfApiToken and -VcfOperations (token exchange
    for the VCF Operations API). Optional otherwise.

.PARAMETER IdentityBrokerTenant
    Identity Broker tenant in the token URL /acs/t/<tenant>/token. Default: CUSTOMER.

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

.PARAMETER NoVsan
    Skip the vSAN LLD (Get-VsanClusterMap.ps1 / New-VsanLldDiagram.ps1). The vSAN part is
    also skipped when those scripts are not found in ..\VsanLld (or next to this script).

.PARAMETER VsanOnly
    vSAN LLD only: no network collection, no network LLD and no network overview. Same
    sources and logins as the full run (-VcfOperations, -SddcManager or -VCenterServer, VCF SSO
    token or credentials). Needs Get-VsanClusterMap.ps1 and New-VsanLldDiagram.ps1 in
    ..\VsanLld (or next to this script).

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
    $token = Read-Host "VCF SSO API token" -AsSecureString
    .\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt-a.example.local

    VCF 9.1 single sign-on: domains and vCenters from VCF Operations, one API token for
    VCF Operations and every vCenter, no other login.

.EXAMPLE
    $token = Read-Host "VCF SSO API token" -AsSecureString
    .\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt-a.example.local -VsanOnly -OutputFolder C:\Reports\vsan

    vSAN LLD only, through VCF Operations: every vSAN cluster of every workload domain, one
    API token, no network map.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $sddc -VcfApiToken $token

    SDDC Manager with its own account, vCenters with the VCF SSO token.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -VCenterServer vc-mgmt-a.example.local, vc-wld01-a.example.local -VcfApiToken $token

    vCenter only mode with VCF SSO: PowerCLI finds the VCF SSO instance of each vCenter.

.EXAMPLE
    .\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $cred -NoPrompt -NoDiagram -OutputFolder D:\Reports\VCF

    Scheduled collection: CSV only, no interactive prompt.

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.6.0
    Changelog:
      1.6.0 (2026-12-18) - Same tabs on the network pages: Index, global overview, one tab per
                           domain (management first, then VI domains in alphabetical order), then
                           the domain overview, the clusters of the domain and a link to its vSAN
                           LLD. Index page: network row and vSAN row.
      1.5.1 (2026-12-18) - vSAN tabs on two levels: one tab per domain (Index, management, VI
                           domains in alphabetical order), then the clusters of the domain.
      1.5.0 (2026-12-18) - vSAN tabs on the index page and on every vSAN LLD page: Index first,
                           then the management domain, then the VI domains in alphabetical order.
                           Compute-only clusters that mount a remote vSAN datastore are drawn
                           (Get-VsanClusterMap 1.2.0 / New-VsanLldDiagram 1.2.0).
      1.4.0 (2026-12-18) - -VsanOnly: vSAN LLD only (no network collection or diagrams), with
                           every source (VCF Operations, SDDC Manager, vCenter) and login mode.
      1.3.0 (2026-12-17) - vSAN LLD per vSAN cluster (Get-VsanClusterMap.ps1 + New-VsanLldDiagram.ps1
                           from ..\VsanLld), vSAN links and warnings in index.html, -NoVsan.
      1.2.0 (2026-12-17) - VCF 9.1 single sign-on: -VcfApiToken, -IdentityBroker and
                           -IdentityBrokerTenant. One VCF SSO API token (VMware Identity Broker)
                           for VCF Operations and every vCenter; fallback to the credentials for a
                           vCenter that refuses it. New -VcfOperations / -OpsCredential inventory
                           source (VCF 9.1: domains and vCenters from VCF Operations), SDDC
                           Manager kept for VCF 5.2 / 9.0 (own credential, not in VCF SSO).
      1.1.1 (2026-12-16) - Signature "Made by valentin@vcollin.com" and copyright in the index footer.
      1.1.0 (2026-12-16) - Network overview: global view and one view per workload domain
                           (New-VcfNetworkOverview.ps1), domains.csv, links in index.html.
      1.0.0 (2026-12-16) - First version: SDDC Manager domains / vCenters (or -VCenterServer
                           without SDDC Manager), collection with Get-VdsNetworkMap.ps1 per
                           vCenter, LLD per cluster with New-VdsLldDiagram.ps1, index page.

    Requires PowerCLI (VCF.PowerCLI or VMware.PowerCLI), Windows PowerShell 5.1 or PowerShell 7+.
    VCF SSO (-VcfApiToken) needs VCF.PowerCLI 9.1+ and VCF 9.1+.
    Requires Get-VdsNetworkMap.ps1 1.1.0+, New-VdsLldDiagram.ps1 1.0.1+ and
    New-VcfNetworkOverview.ps1 1.0.0+ in the same folder. Optional: Get-VsanClusterMap.ps1 and
    New-VsanLldDiagram.ps1 1.0.0+ in ..\VsanLld (or in the same folder) for the vSAN LLD.
#>

[CmdletBinding(DefaultParameterSetName = 'Sddc')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Sddc')]
    [string]$SddcManager,

    [Parameter(Mandatory = $false, ParameterSetName = 'Sddc')]
    [System.Management.Automation.PSCredential]$SddcCredential,

    [Parameter(Mandatory = $true, ParameterSetName = 'VCenter')]
    [string[]]$VCenterServer,

    [Parameter(Mandatory = $true, ParameterSetName = 'Ops')]
    [string]$VcfOperations,

    [Parameter(Mandatory = $false, ParameterSetName = 'Ops')]
    [System.Management.Automation.PSCredential]$OpsCredential,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.PSCredential]$VCenterCredential,

    [Parameter(Mandatory = $false)]
    [System.Security.SecureString]$VcfApiToken,

    [Parameter(Mandatory = $false)]
    [string]$IdentityBroker,

    [Parameter(Mandatory = $false)]
    [string]$IdentityBrokerTenant = "CUSTOMER",

    [Parameter(Mandatory = $false, ParameterSetName = 'Sddc')]
    [Parameter(Mandatory = $false, ParameterSetName = 'Ops')]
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
    [switch]$NoVsan,

    [Parameter(Mandatory = $false)]
    [switch]$VsanOnly,

    [Parameter(Mandatory = $false)]
    [switch]$NoPrompt,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCertificateCheck
)

$ScriptVersion = "1.3.0"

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

# VCF Operations REST call (suite-api), with the VCF SSO bearer token or an OpsToken
function Invoke-OpsApi {
    param([string]$Method = "GET", [string]$Path, $Body, [string]$Auth)
    $params = @{
        Method      = $Method
        Uri         = "https://$VcfOperations$Path"
        ContentType = "application/json"
        Headers     = @{ Accept = "application/json" }
        ErrorAction = "Stop"
    }
    if ($Auth) { $params.Headers.Authorization = $Auth }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 5) }
    if ($SkipCertificateCheck -and $PSVersionTable.PSVersion.Major -ge 6) { $params.SkipCertificateCheck = $true }
    return Invoke-RestMethod @params
}

# First non-empty property among several possible names (API field names vary by version)
function Get-FirstProp {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    foreach ($n in $Names) {
        $pp = $Object.PSObject.Properties[$n]
        if ($pp -and $null -ne $pp.Value -and "$($pp.Value)" -ne '') { return $pp.Value }
    }
    return $null
}

# "https://vc01.example.local/sdk" or "vc01.example.local:443" -> "vc01.example.local"
function ConvertTo-HostName {
    param([string]$Url)
    return (("$Url".Trim() -replace '^[a-zA-Z]+://', '') -split '[/:]')[0]
}

# Value of a resource identifier (VCURL...): {identifierType:{name},value} or {name,value}
function Get-OpsIdentifier {
    param($Identifiers, [string]$Pattern)
    foreach ($i in @($Identifiers)) {
        $n = if ($i.identifierType) { $i.identifierType.name } else { $i.name }
        if ("$n" -match $Pattern -and $i.value) { return "$($i.value)" }
    }
    return $null
}

# VCF SSO: API token -> bearer token at VCF Identity Broker (VCF 9.1+)
function Get-VcfSsoBearer {
    $params = @{
        Method      = "POST"
        Uri         = "https://$IdentityBroker/acs/t/$IdentityBrokerTenant/token"
        ContentType = "application/x-www-form-urlencoded"
        Body        = "grant_type=$([uri]::EscapeDataString('urn:custom:vcf:params:oauth:grant-type:api-token'))&api_token=$([uri]::EscapeDataString($apiTokenText))"
        ErrorAction = "Stop"
    }
    if ($SkipCertificateCheck -and $PSVersionTable.PSVersion.Major -ge 6) { $params.SkipCertificateCheck = $true }
    $resp = Invoke-RestMethod @params
    if (-not $resp.access_token) { throw "no access_token in the Identity Broker answer" }
    return $resp.access_token
}

# VCF SSO login to a vCenter (PowerCLI 9.1+). Returns the connection, or $null when refused.
function Connect-VCenterSso {
    param([string]$Server)
    try {
        if ($IdentityBroker -and (Get-Command New-VcfOAuthSecurityContext -ErrorAction SilentlyContinue)) {
            $ctx = New-VcfOAuthSecurityContext -IdentityBrokerHostname $IdentityBroker -ApiToken $apiTokenText -ErrorAction Stop
            return Connect-VIServer -Server $Server -VcfOAuthSecurityContext $ctx -ErrorAction Stop
        }
        return Connect-VIServer -Server $Server -VcfApiToken $apiTokenText -ErrorAction Stop
    } catch {
        Write-Log "$($Server): VCF SSO login refused: $($_.Exception.Message)" "WARN"
        return $null
    }
}

#endregion

#region --- Checks ---

$collector = Join-Path $PSScriptRoot "Get-VdsNetworkMap.ps1"
$drawer    = Join-Path $PSScriptRoot "New-VdsLldDiagram.ps1"
$overviewScript = Join-Path $PSScriptRoot "New-VcfNetworkOverview.ps1"
# vSAN LLD scripts: ..\VsanLld (repository layout) or next to this script
$vsanCollector = $null; $vsanDrawer = $null
if (-not $NoVsan) {
    foreach ($dir in @((Join-Path (Split-Path -Parent $PSScriptRoot) "VsanLld"), $PSScriptRoot)) {
        $c1 = Join-Path $dir "Get-VsanClusterMap.ps1"; $c2 = Join-Path $dir "New-VsanLldDiagram.ps1"
        if ((Test-Path $c1 -PathType Leaf) -and (Test-Path $c2 -PathType Leaf)) { $vsanCollector = $c1; $vsanDrawer = $c2; break }
    }
    if (-not $vsanCollector) { Write-Log "vSAN scripts (Get-VsanClusterMap.ps1, New-VsanLldDiagram.ps1) not found in ..\VsanLld: no vSAN LLD." "WARN" }
}
if ($VsanOnly -and ($NoVsan -or -not $vsanCollector)) {
    Write-Log "-VsanOnly needs the vSAN scripts (..\VsanLld\Get-VsanClusterMap.ps1 and New-VsanLldDiagram.ps1) and cannot be used with -NoVsan." "ERROR"
    exit 1
}
foreach ($s in $(if ($VsanOnly) { @() } else { @($collector) + $(if (-not $NoDiagram) { @($drawer, $overviewScript) } else { @() }) })) {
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
$opsMode  = ($PSCmdlet.ParameterSetName -eq 'Ops')
$useSso = $null -ne $VcfApiToken
$apiTokenText = $null
$ssoBearer = $null
if ($useSso) {
    $apiTokenText = [System.Net.NetworkCredential]::new('', $VcfApiToken).Password
    if ($opsMode -and -not $IdentityBroker) {
        Write-Log "-IdentityBroker is required with -VcfApiToken and -VcfOperations (FQDN of the VCF Identity Broker)." "ERROR"
        exit 1
    }
    $connectCmd = Get-Command Connect-VIServer
    if (-not $connectCmd.Parameters.ContainsKey('VcfApiToken') -and -not $connectCmd.Parameters.ContainsKey('VcfOAuthSecurityContext')) {
        Write-Log "This PowerCLI has no VCF SSO support: install VCF.PowerCLI 9.1 or later." "ERROR"
        exit 1
    }
    if ($IdentityBroker) {
        try {
            $ssoBearer = Get-VcfSsoBearer
            Write-Log "VCF SSO: API token accepted by $IdentityBroker" "SUCCESS"
        } catch {
            Write-Log "VCF SSO: token exchange at $IdentityBroker failed: $($_.Exception.Message)" "ERROR"
            exit 1
        }
    }
}
# SDDC Manager does not take part in VCF SSO: it always uses its own credential.
# With VCF SSO, vCenter credentials are only asked when a vCenter refuses the token.
if ($opsMode -and -not $ssoBearer -and -not $OpsCredential) {
    if ($NoPrompt) {
        Write-Log "-OpsCredential (or -VcfApiToken with -IdentityBroker) is required with -VcfOperations and -NoPrompt." "ERROR"
        exit 1
    }
    $OpsCredential = Get-Credential -Message "VCF Operations account ($VcfOperations)"
    if (-not $OpsCredential) { exit 1 }
}
if ($sddcMode -and -not $SddcCredential) {
    if ($NoPrompt) {
        Write-Log "-SddcCredential is required with -NoPrompt." "ERROR"
        exit 1
    }
    $SddcCredential = Get-Credential -Message "SDDC Manager account ($SddcManager)"
    if (-not $SddcCredential) { exit 1 }
}
if (-not $VCenterCredential -and -not $useSso) {
    if ($sddcMode) { $VCenterCredential = $SddcCredential }
    elseif ($opsMode) { $VCenterCredential = $null }  # asked per vCenter if needed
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
if ($opsMode) {
    # VCF 9.1+: workload domains and vCenters from VCF Operations (VCF integrations)
    Write-Log "Connecting to VCF Operations: $VcfOperations"
    $dumpFolder = Join-Path $OutputFolder "ops-discovery"
    if (-not (Test-Path $dumpFolder)) { New-Item -ItemType Directory -Path $dumpFolder -Force | Out-Null }
    $saveJson = { param($Obj, [string]$Name) try { $Obj | ConvertTo-Json -Depth 12 | Set-Content -Path (Join-Path $dumpFolder $Name) -Encoding UTF8 } catch { } }
    try {
        if ($ssoBearer) {
            $opsAuth = "Bearer $ssoBearer"
        } else {
            $acq = Invoke-OpsApi -Method POST -Path "/suite-api/api/auth/token/acquire" -Body @{
                username = $OpsCredential.UserName
                password = $OpsCredential.GetNetworkCredential().Password
            }
            if (-not $acq.token) { throw "no token in the answer" }
            $opsAuth = "OpsToken $($acq.token)"
        }
        $adapters = Invoke-OpsApi -Path "/suite-api/api/adapters" -Auth $opsAuth
        & $saveJson $adapters "adapters.json"
    } catch {
        Write-Log "VCF Operations API error: $_" "ERROR"
        exit 1
    }
    Write-Log "VCF Operations: connected ($(if ($ssoBearer) { 'VCF SSO token' } else { $OpsCredential.UserName }))" "SUCCESS"
    $instances = @($adapters.adapterInstancesInfoDto)
    $found = [System.Collections.Generic.List[object]]::new()
    # 1. VCF integrations -> domains (name, type, vCenter)
    foreach ($a in @($instances | Where-Object { "$($_.resourceKey.adapterKindKey) $($_.resourceKey.resourceKindKey)" -match 'VCF' })) {
        try { $resp = Invoke-OpsApi -Path "/suite-api/api/integrations/vcf/$($a.id)/domains" -Auth $opsAuth } catch { Write-Verbose "No domains for adapter $($a.id): $_"; continue }
        & $saveJson $resp "vcf-$($a.id)-domains.json"
        $list = if ($resp -is [array]) { $resp } else { @($resp.PSObject.Properties | Where-Object { $_.Value -is [array] } | Select-Object -First 1 | ForEach-Object { $_.Value }) }
        foreach ($d in $list) {
            $dName = Get-FirstProp $d @('domainName', 'name')
            $dId   = Get-FirstProp $d @('domainId', 'id')
            $dType = Get-FirstProp $d @('domainType', 'type')
            $vcUrl = Get-FirstProp $d @('vcUrl', 'vcenterUrl', 'vCenterUrl', 'vcenterFqdn')
            if ((-not $vcUrl -or -not $dType) -and $dId) {
                try {
                    $det = Invoke-OpsApi -Path "/suite-api/api/integrations/vcf/$($a.id)/domains/$dId" -Auth $opsAuth
                    & $saveJson $det "vcf-$($a.id)-domain-$dId.json"
                    if (-not $vcUrl) { $vcUrl = Get-FirstProp $det @('vcUrl', 'vcenterUrl') }
                    if (-not $vcUrl -and $det.vcfDomainVcenter) { $vcUrl = Get-OpsIdentifier $det.vcfDomainVcenter.resourceIdentifiers 'VCURL' }
                    if (-not $dType) { $dType = Get-FirstProp $det @('domainType', 'type') }
                    if (-not $dName) { $dName = Get-FirstProp $det @('domainName', 'name') }
                } catch { Write-Verbose "Domain $dId details: $_" }
            }
            if (-not $vcUrl) { Write-Log "Domain $($dName): no vCenter in VCF Operations, skipped." "WARN"; continue }
            $found.Add([PSCustomObject]@{ Domain = "$dName"; Type = "$dType"; VCenter = (ConvertTo-HostName $vcUrl) })
        }
    }
    # 2. No VCF integration readable: one entry per vCenter adapter instance
    if ($found.Count -eq 0) {
        Write-Log "No VCF domain found in VCF Operations, using its vCenter adapters." "WARN"
        foreach ($a in @($instances | Where-Object { $_.resourceKey.adapterKindKey -eq 'VMWARE' })) {
            $vcUrl = Get-OpsIdentifier $a.resourceKey.resourceIdentifiers 'VCURL'
            if ($vcUrl) { $found.Add([PSCustomObject]@{ Domain = "$($a.resourceKey.name)"; Type = ""; VCenter = (ConvertTo-HostName $vcUrl) }) }
        }
    }
    $seen = @{}
    foreach ($f in $found) {
        if (-not $f.VCenter -or $seen[$f.VCenter]) { continue }
        $seen[$f.VCenter] = $true
        if (-not $f.Domain) { $f.Domain = ($f.VCenter -split '\.')[0] }
        $f.Type = if ($f.Type -match 'MGMT|MANAGEMENT') { 'MANAGEMENT' } elseif ($f.Type) { 'VI' } elseif ($f.Domain -match 'm01|mgmt|management') { 'MANAGEMENT' } else { 'VI' }
    }
    $found = @($found | Where-Object { $_.VCenter } | Sort-Object VCenter -Unique)
    Write-Log "$($found.Count) workload domain(s) / vCenter(s) in VCF Operations (raw answers in $dumpFolder)" "SUCCESS"
    foreach ($f in ($found | Sort-Object @{ Expression = { if ($_.Type -eq 'MANAGEMENT') { 0 } else { 1 } } }, Domain)) {
        if ($DomainName -and -not @($DomainName | Where-Object { $f.Domain -like $_ }).Count) { continue }
        $targets.Add([PSCustomObject]@{ Domain = $f.Domain; Type = $f.Type; Status = ""; VCenter = $f.VCenter; Version = "" })
    }
} elseif (-not $sddcMode) {
    # vCenter only: no SDDC Manager, one entry per vCenter
    foreach ($v in $VCenterServer) {
        $targets.Add([PSCustomObject]@{ Domain = ($v -split '\.')[0]; Type = "vCenter"; Status = ""; VCenter = $v; Version = "" })
    }
} else {
Write-Log "Connecting to SDDC Manager: $SddcManager"
$token = $null
try {
    if (-not $token) {
        $tokenResp = Invoke-SddcApi -Method POST -Path "/v1/tokens" -Body @{
            username = $SddcCredential.UserName
            password = $SddcCredential.GetNetworkCredential().Password
        }
        $token = $tokenResp.accessToken
        if (-not $token) { throw "no access token in the answer" }
        $domains  = @((Invoke-SddcApi -Path "/v1/domains"  -Token $token).elements)
    }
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
    $entry = [PSCustomObject]@{ Domain = $t.Domain; Type = $t.Type; VCenter = $t.VCenter; Version = $t.Version; Status = ""; Clusters = @(); Csv = ""; Folder = $safe; Overview = $null; Vsan = @(); VsanStatus = "" }
    $results.Add($entry)

    # Connect (a second credential is asked once if the first one fails)
    $server = $null
    if ($useSso) {
        $server = Connect-VCenterSso -Server $t.VCenter
        if ($server) { Write-Log "$($t.VCenter): connected with VCF SSO" "SUCCESS" }
    }
    $cred = if ($VCenterCredential) { $VCenterCredential } elseif ($SddcCredential) { $SddcCredential } else { $null }
    for ($attempt = 1; $attempt -le 2 -and -not $server; $attempt++) {
        if (-not $cred) {
            if ($NoPrompt) { break }
            $cred = Get-Credential -Message "vCenter account for $($t.VCenter) (domain $($t.Domain))"
            if (-not $cred) { break }
        }
        try {
            $server = Connect-VIServer -Server $t.VCenter -Credential $cred -ErrorAction Stop
        } catch {
            Write-Log "$($t.VCenter): login failed with $($cred.UserName): $($_.Exception.Message)" "WARN"
            $cred = $null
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
        $prefix = Join-Path $domFolder $safe
        if ($VsanOnly) {
            $entry.Status = "vSAN only (no network map)"
        } else {
        & $collector -vCenterServer $t.VCenter -OutputFolder $domFolder -FilePrefix $safe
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
        }

        # vSAN LLD (own try: a vSAN error must not hide the network result)
        if ($vsanCollector) {
            try {
                & $vsanCollector -vCenterServer $t.VCenter -OutputFolder $domFolder -FilePrefix "$safe-vsan"
                if (Test-Path "$prefix-vsan-VsanClusters.csv") {
                    $entry.VsanStatus = "collected"
                    if (-not $NoDiagram) {
                        $entry.Vsan = @(& $vsanDrawer -InputPath "$prefix-vsan" -OutputFolder $domFolder -Format $Format -PassThru)
                        $entry.VsanStatus = "$($entry.Vsan.Count) vSAN cluster(s)"
                    }
                } else {
                    $entry.VsanStatus = "no vSAN cluster (or vSAN collection failed, see the log)"
                }
            } catch {
                $entry.VsanStatus = "vSAN error: $($_.Exception.Message)"
                Write-Log "$($t.VCenter): vSAN: $_" "ERROR"
            }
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
# vSAN tabs (index page and every vSAN LLD page): Index, management domain, then VI domains
# in alphabetical order, clusters by name inside a domain
$isMgmt = { param($R) "$($R.Type)" -match 'MANAGEMENT' -or ("$($R.Type)" -eq 'vCenter' -and $R.Domain -match 'm01|mgmt|management') }
$vsanTabs = @(foreach ($r in @($results | Sort-Object @{ Expression = { if (& $isMgmt $_) { 0 } else { 1 } } }, Domain)) {
    foreach ($v in @(@($r.Vsan) | Where-Object { $_.Html } | Sort-Object Cluster)) {
        [ordered]@{ id = "$($v.Cluster)"; f = "$($v.File)"; g = "$($r.Domain)"; t = $(if (& $isMgmt $r) { "Management" } else { "VI" }); a = "$($v.Architecture)"; m = "$($v.Mode)"; h = $v.Hosts; v = "$($v.Vendors)"; path = (& $rel $v.Html) }
    }
})
$vsanTabsHtml = ""
if ($vsanTabs.Count) {
    $domTabs = @($vsanTabs | Group-Object { $_.g } | Sort-Object { [array]::IndexOf(@($vsanTabs | ForEach-Object { $_.g }), $_.Name) })
    foreach ($tab in $vsanTabs) {
        $page = Join-Path $OutputFolder $tab.path
        if (-not (Test-Path $page)) { continue }
        $up = '../' * @($tab.path -split '/').Count; $up = $up.Substring(3)
        $nav = @([ordered]@{ idx = $true; u = "${up}index.html" }) + @($vsanTabs | ForEach-Object { [ordered]@{ id = $_.id; f = $_.f; g = $_.g; t = $_.t; a = $_.a; m = $_.m; h = $_.h; v = $_.v; u = "$up$($_.path)" } })
        $navJson = (ConvertTo-Json -InputObject @($nav) -Depth 4 -Compress) -replace '</', '<\/'
        $html = [System.IO.File]::ReadAllText($page)
        $html = [regex]::Replace($html, '/\*NAV\*/.*?/\*NAV\*/', [System.Text.RegularExpressions.MatchEvaluator] { param($mm) "/*NAV*/$navJson/*NAV*/" })
        [System.IO.File]::WriteAllText($page, $html, (New-Object System.Text.UTF8Encoding($false)))
    }
}
# Network tabs (index page, network overviews and every network LLD page): Index, global
# overview, one tab per domain (management first, then VI domains in alphabetical order),
# then on a domain page: domain overview and the clusters of the domain
$netDoms = @(foreach ($r in @($results | Sort-Object @{ Expression = { if (& $isMgmt $_) { 0 } else { 1 } } }, Domain)) {
    $cls = @(@($r.Clusters) | Where-Object { $_.Html } | Sort-Object Cluster | ForEach-Object { [ordered]@{ id = "$($_.Cluster)"; path = (& $rel $_.Html) } })
    $ov = if ($r.Overview -and $r.Overview.Html) { & $rel $r.Overview.Html } else { "" }
    if (-not $cls.Count -and -not $ov) { continue }
    $vs = @($vsanTabs | Where-Object { $_.g -eq "$($r.Domain)" } | Select-Object -First 1)
    [ordered]@{ g = "$($r.Domain)"; t = $(if (& $isMgmt $r) { "Management" } else { "VI" }); ov = $ov; cls = $cls; vsan = $(if ($vs.Count) { $vs[0].path } else { "" }) }
})
$globalPath = if ($globalOverview -and $globalOverview.Html) { & $rel $globalOverview.Html } else { "" }
$netNavHtml = {
    param([string]$Page, [string]$CurDom)
    $up = ""; if ($Page) { $up = '../' * @($Page -split '/').Count; $up = $up.Substring(3) }
    $a = { param([string]$Path, [string]$Label, [string]$Small, [bool]$Cur) "<a href=`"$(ConvertTo-HtmlText "$up$Path")`"$(if ($Cur) { ' aria-current="page"' })>$(ConvertTo-HtmlText $Label)$(if ($Small) { "<small>$(ConvertTo-HtmlText $Small)</small>" })</a>" }
    $row1 = (& $a "index.html" "Index" "" (-not $Page)) + $(if ($globalPath) { & $a $globalPath "Overview" "every domain" ($Page -eq $globalPath) }) +
        (($netDoms | ForEach-Object { & $a $(if ($_.ov) { $_.ov } else { $_.cls[0].path }) $_.g "$($_.t) · $(@($_.cls).Count) cluster$(if (@($_.cls).Count -gt 1) { 's' })" ($_.g -eq $CurDom) }) -join '')
    $html = "<nav class=`"ntabs`"><span class=`"lbl`">Network</span>$row1</nav>"
    $d = $netDoms | Where-Object { $_.g -eq $CurDom } | Select-Object -First 1
    if ($d) {
        $row2 = $(if ($d.ov) { & $a $d.ov "Domain overview" "" ($Page -eq $d.ov) }) + ((@($d.cls) | ForEach-Object { & $a $_.path $_.id "" ($Page -eq $_.path) }) -join '') + $(if ($d.vsan) { & $a $d.vsan "vSAN LLD" "" $false })
        $html += "<nav class=`"ntabs sub`">$row2</nav>"
    }
    return $html
}
$netNavCss = '.ntabs{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin:10px 0 0}.ntabs .lbl{font:700 11px "Segoe UI",sans-serif;letter-spacing:.6px;text-transform:uppercase;color:#8fb3d6;margin-right:4px}.ntabs a{font:600 13.5px "Segoe UI",sans-serif;padding:5px 14px;border-radius:16px;background:#1d3b5c;color:#c9e4f7;text-decoration:none;border:1px solid #33577d}.ntabs a[aria-current=page]{background:#3b78c4;color:#fff;border-color:#3b78c4}.ntabs small{display:inline;font-weight:400;font-size:11px;opacity:.85;margin-left:6px;color:inherit}.ntabs.sub a{font-size:12.5px;padding:4px 12px;border-radius:8px;background:#12304f}.ntabs.sub a[aria-current=page]{background:#e8eff6;color:#0a2540;border-color:#e8eff6}'
$netPages = @()
if ($globalPath) { $netPages += [ordered]@{ path = $globalPath; dom = "" } }
foreach ($d in $netDoms) {
    if ($d.ov) { $netPages += [ordered]@{ path = $d.ov; dom = $d.g } }
    foreach ($c in @($d.cls)) { $netPages += [ordered]@{ path = $c.path; dom = $d.g } }
}
foreach ($np in $netPages) {
    $page = Join-Path $OutputFolder $np.path
    if (-not (Test-Path $page)) { continue }
    $html = [System.IO.File]::ReadAllText($page)
    if ($html -notmatch '<p id="sub"></p>') { continue }
    $navBlock = & $netNavHtml $np.path $np.dom
    $html = $html.Replace('</style>', "$netNavCss</style>").Replace('<p id="sub"></p>', "<p id=`"sub`"></p>$navBlock")
    [System.IO.File]::WriteAllText($page, $html, (New-Object System.Text.UTF8Encoding($false)))
}
$vsanTabsHtml = ""
if ($vsanTabs.Count) {
    $idxPill = if ($netDoms.Count) { "" } else { "<a href=`"index.html`" aria-current=`"page`">Index</a>" }
    $vsanTabsHtml = "<nav class=`"dtabs`"><span class=`"lbl`">vSAN</span>$idxPill" + (($domTabs | ForEach-Object { $first = $_.Group[0]; "<a href=`"$(ConvertTo-HtmlText $first.path)`">$(ConvertTo-HtmlText $_.Name)<small>$(ConvertTo-HtmlText "$($first.t) · $($_.Count) cluster$(if ($_.Count -gt 1) { 's' })")</small></a>" }) -join '') + "</nav>"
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
    $vsanBlock = ""
    if (@($r.Vsan).Count) {
        $vsanRows = (@($r.Vsan) | ForEach-Object {
            $links = @()
            if ($_.Html)   { $links += "<a href=`"$(ConvertTo-HtmlText (& $rel $_.Html))`">HTML</a>" }
            if ($_.DrawIo) { $links += "<a href=`"$(ConvertTo-HtmlText (& $rel $_.DrawIo))`">draw.io</a>" }
            $warn = if ($_.Warnings -gt 0) { "<span class=`"w`">$($_.Warnings) warning(s)</span><small>$(ConvertTo-HtmlText ($_.Findings -join ' · '))</small>" } else { "<span class=`"ok`">no warning</span>" }
            "<tr><td>$(ConvertTo-HtmlText $_.Cluster)</td><td>$(ConvertTo-HtmlText "$($_.Architecture) · $($_.Mode)")</td><td>$($_.Hosts)</td><td>$warn</td><td>$($links -join ' · ')</td></tr>"
        }) -join ''
        $vsanBlock = "<h3>vSAN</h3><table><thead><tr><th>Cluster</th><th>vSAN</th><th>Hosts</th><th>Checks</th><th>vSAN LLD</th></tr></thead><tbody>$vsanRows</tbody></table>"
    } elseif ($r.VsanStatus) {
        $vsanBlock = "<h3>vSAN</h3><p>$(ConvertTo-HtmlText $r.VsanStatus)</p>"
    }
    "<section><h2>$(ConvertTo-HtmlText $r.Domain) <small>$(ConvertTo-HtmlText $r.Type)</small></h2><p>vCenter $(ConvertTo-HtmlText $r.VCenter) $(ConvertTo-HtmlText $r.Version) · $(ConvertTo-HtmlText $r.Status)$csv</p>$(if (-not $VsanOnly) { "<table><thead><tr><th>Cluster</th><th>Hosts</th><th>Sites</th><th>Checks</th><th>LLD</th></tr></thead><tbody>$clusterRows</tbody></table>" })$vsanBlock</section>"
}
$globalBlock = ""
if ($globalOverview) {
    $gl = @()
    if ($globalOverview.Html)   { $gl += "<a href=`"$(ConvertTo-HtmlText (& $rel $globalOverview.Html))`">HTML</a>" }
    if ($globalOverview.DrawIo) { $gl += "<a href=`"$(ConvertTo-HtmlText (& $rel $globalOverview.DrawIo))`">draw.io</a>" }
    $gw = if ($globalOverview.Warnings) { " · <span class=`"w`">$($globalOverview.Warnings) cross-domain warning(s)</span>" } else { "" }
    $globalBlock = "<section><h2>Network overview <small>every domain on one page</small></h2><p>$($gl -join ' · ')$gw</p></section>"
}
$sourceName = if ($sddcMode) { $SddcManager } elseif ($opsMode) { $VcfOperations } else { $VCenterServer -join ', ' }
$sourceText = if ($sddcMode) { "SDDC Manager $SddcManager" } elseif ($opsMode) { "VCF Operations $VcfOperations" } else { "vCenter $($VCenterServer -join ', ')" }
$mapTitle = if ($VsanOnly) { "VCF vSAN map" } else { "VCF network map" }
$index = @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$mapTitle - $(ConvertTo-HtmlText $sourceName)</title>
<style>
body{margin:0;font:15px/1.5 "Segoe UI",system-ui,sans-serif;color:#0a2540;background:#fff}
header{background:#0a2540;color:#fff;padding:22px 28px}h1{font-weight:300;font-size:32px;margin:0 0 4px}header p{margin:0;color:#c9e4f7}
main{padding:10px 28px 40px;max-width:1200px}section{margin:26px 0}h3{font-size:16px;margin:16px 0 4px}h2{font-size:22px;margin:0 0 2px}h2 small{font-size:13px;color:#4b6178;font-weight:400}
p{margin:0 0 10px;color:#4b6178}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:7px 10px;border-bottom:1px solid #d8e2ec;vertical-align:top}th{color:#4b6178;font-weight:600}
a{color:#0b62c4}.w{color:#c0264f;font-weight:600}
$netNavCss
.dtabs .lbl{font:700 11px "Segoe UI",sans-serif;letter-spacing:.6px;text-transform:uppercase;color:#8fb3d6;margin-right:4px;align-self:center}
.dtabs{display:flex;gap:6px;flex-wrap:wrap;margin-top:12px}.dtabs a{font:600 13.5px "Segoe UI",sans-serif;padding:5px 14px;border-radius:16px;background:#1d3b5c;color:#c9e4f7;text-decoration:none;border:1px solid #33577d}.dtabs a[aria-current=page]{background:#3b78c4;color:#fff;border-color:#3b78c4}.dtabs small{display:inline;font-weight:400;font-size:11px;opacity:.85;margin-left:6px;color:inherit}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin:12px 0 -22px}.tabs a{font:600 13px "Segoe UI",sans-serif;padding:5px 12px;border-radius:8px 8px 0 0;background:#1d3b5c;color:#c9e4f7;text-decoration:none}.tabs a[aria-current=page]{background:#fff;color:#0a2540}.tabs small{display:block;font-weight:400;font-size:11px;opacity:.8;color:inherit}.ok{color:#178a5a}small{display:block;color:#4b6178}
footer{color:#4b6178;font-size:12px;padding:0 28px 30px}
</style></head><body>
<header><h1>$mapTitle</h1><p>$(ConvertTo-HtmlText $sourceText) · $($results.Count) $(if ($sddcMode -or $opsMode) { 'workload domain(s)' } else { 'vCenter(s)' }) · generated $(Get-Date -Format 'yyyy-MM-dd HH:mm')</p>$(if ($netDoms.Count) { & $netNavHtml "" "" })$vsanTabsHtml</header>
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
    $lvl = if ($r.Status -like "collected*" -or ($VsanOnly -and $r.Status -like "vSAN only*" -and $r.VsanStatus -match 'vSAN cluster\(s\)|^collected')) { "SUCCESS" } else { "ERROR" }
    $warn = (@($r.Clusters) | Measure-Object -Property Warnings -Sum).Sum
    Write-Log "$($r.Domain) ($($r.VCenter)): $($r.Status)$(if ($warn) { ", $warn warning(s)" })$(if ($r.VsanStatus) { " · vSAN: $($r.VsanStatus)" })" $lvl
}
Write-Log "Index: $indexPath" "SUCCESS"
if ($globalOverview -and $globalOverview.Html) { Write-Log "Overview: $($globalOverview.Html)" "SUCCESS" }

#endregion

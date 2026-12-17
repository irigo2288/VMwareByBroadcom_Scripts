<#
.SYNOPSIS
    Interactive generator of the JSON spec used to stretch a vSAN cluster (management or
    workload domain) across two availability zones in VMware Cloud Foundation 9.x.

.DESCRIPTION
    The script asks the engineer a series of questions (in English), checks every answer
    (IPv4, CIDR, FQDN, VLAN, host IDs, IP ranges...) and writes a ClusterUpdateSpec JSON file:

        { "clusterStretchSpec": { ... } }

    The same file is used for the two API calls, sent from VCF Operations (VCF 9.x):
    Developer Center > APIs & SDKs > SDDC Manager API Explorer, select the VCF instance.
        POST  /v1/clusters/{id}/validations   (validate, must return SUCCEEDED)
        PATCH /v1/clusters/{id}               (run the stretch)

    The script does NOT connect to VCF Operations, SDDC Manager, vCenter or NSX: every
    value is typed by hand.

    Covered cases:
      - Management domain or workload domain cluster
      - Cluster WITH NSX overlay (host TEP IP pool + uplink profile + network profile for AZ2)
        or WITHOUT overlay (TEP-less cluster: networkSpec only holds
        nsxClusterSpec.overlayVtepSpec.vtepType = NO_IP)
      - vSAN witness appliance with vSAN traffic on its management interface (vmk0)
        or on its dedicated vSAN / witness interface (vmk1)
      - One or more vSphere Distributed Switches (same vmnic mapping on every AZ2 host)
      - NSX Edge cluster hosted on the cluster (isEdgeClusterConfiguredForMultiAZ)

    Built from the VCF 9.0 SDDC Manager API reference (ClusterStretchSpec, ClusterUpdateSpec)
    and the VCF 9.0 / 9.1 procedure "Stretch a Cluster" (techdocs.broadcom.com).
    VCF 9.x only: VCF 5.x has no TEP-less clusters and no overlayVtepSpec.
    See the README for the sources and the assumptions still to be checked in a lab.

.PARAMETER OutputPath
    JSON file to write. Default: .\stretch-<cluster>-<date>.json in the current folder.

.EXAMPLE
    .\New-VcfStretchClusterSpec.ps1

.EXAMPLE
    .\New-VcfStretchClusterSpec.ps1 -OutputPath C:\VCF\stretch-wld01-cl01.json

.EXAMPLE
    .\New-VcfStretchClusterSpec.ps1 -WhatIf
    Asks all the questions and shows the JSON, but writes no file.

.NOTES
    Author       : Valentin Collin (valentin@vcollin.com)
    Version      : 1.3.0
    Changelog:
      1.3.0 (2026-12-17) - Without overlay (TEP-less cluster), the JSON now has
                           networkSpec.nsxClusterSpec.overlayVtepSpec.vtepType = NO_IP: without
                           it SDDC Manager answers "Cannot Stretch Tep Less Cluster With TEP
                           Config" (checked on a customer platform). Next steps and hints now
                           point to the API Explorer in VCF Operations.
      1.2.0 (2026-12-17) - Removed Test-IpInCidr and the "IP inside the subnet" checks on the
                           TEP gateway, TEP IP ranges and witness IP (the function was not found
                           on some customer workstations). These IPs are still checked as IPv4,
                           and TEP ranges still must not overlap or contain the gateway.
      1.1.1 (2026-12-15) - Documentation: author, version and changelog added. No code change.
      1.1.0 (2026-12-14) - Asks the number of vDS and uplinks per vDS; NSX uplink subsets and
                           single-uplink teaming handled.
      1.0.0 (2026-12-14) - First version: interactive clusterStretchSpec JSON generator
                           (management / workload domain, with or without NSX overlay).

    Target       : VMware Cloud Foundation 9.x (SDDC Manager API 9.0 and later)
    Requirements : Windows PowerShell 5.1 or PowerShell 7+. No module needed (no PowerCLI
                   cmdlet is called: the script only builds a JSON file).
    Read-only    : nothing is changed on the platform.
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputPath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

#region --- Console helpers ---

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host ('=' * 70) -ForegroundColor DarkCyan
    Write-Host " $Title" -ForegroundColor Cyan
    Write-Host ('=' * 70) -ForegroundColor DarkCyan
}

function Write-Hint {
    param([string]$Text)
    Write-Host "  $Text" -ForegroundColor DarkGray
}

function Write-Warn {
    param([string]$Text)
    Write-Host "  WARNING: $Text" -ForegroundColor Yellow
}

function Read-Value {
    <#
      Asks a question until the answer passes the validator.
      Validator: scriptblock that receives the answer and returns $null (OK) or an error text.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [string]$Default,
        [scriptblock]$Validator,
        [switch]$AllowEmpty
    )
    while ($true) {
        $label = $Prompt
        if ($Default) { $label = "$Prompt [$Default]" }
        $answer = Read-Host -Prompt $label
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim()
        if (-not $answer -and $Default) { $answer = $Default }
        if (-not $answer) {
            if ($AllowEmpty) { return '' }
            # Answers piped from a file: stop instead of looping forever at end of input
            if ([Console]::IsInputRedirected) { throw "No answer for '$Prompt' (end of redirected input)." }
            Write-Host '  A value is required.' -ForegroundColor Red
            continue
        }
        if ($Validator) {
            $err = & $Validator $answer
            if ($err) {
                Write-Host "  $err" -ForegroundColor Red
                continue
            }
        }
        return $answer
    }
}

function Read-YesNo {
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [bool]$Default = $false
    )
    $d = 'n'
    if ($Default) { $d = 'y' }
    $answer = Read-Value -Prompt "$Prompt (y/n)" -Default $d -Validator {
        param($v) if ($v -notmatch '^(y|yes|n|no)$') { 'Answer y or n.' }
    }
    return ($answer -match '^y')
}

function Read-Int {
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [Parameter(Mandatory = $true)][int]$Min,
        [Parameter(Mandatory = $true)][int]$Max,
        [string]$Default
    )
    $v = Read-Value -Prompt $Prompt -Default $Default -Validator {
        param($x)
        $n = 0
        if (-not [int]::TryParse($x, [ref]$n)) { return 'Enter a whole number.' }
        if ($n -lt $Min -or $n -gt $Max) { return "Enter a number between $Min and $Max." }
    }.GetNewClosure()
    return [int]$v
}

function Read-Choice {
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [Parameter(Mandatory = $true)][string[]]$Options,
        [int]$DefaultIndex = 1
    )
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ("    {0}) {1}" -f ($i + 1), $Options[$i])
    }
    $n = Read-Int -Prompt $Prompt -Min 1 -Max $Options.Count -Default "$DefaultIndex"
    return ($n - 1)
}

#endregion

#region --- Validation helpers ---

function Test-IPv4 {
    param([string]$Value)
    if ($Value -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $false }
    foreach ($o in 1..4) { if ([int]$Matches[$o] -gt 255) { return $false } }
    return $true
}

function ConvertTo-UInt32Ip {
    param([string]$Ip)
    $b = $Ip.Split('.') | ForEach-Object { [uint32]$_ }
    return [uint32](($b[0] * 16777216) + ($b[1] * 65536) + ($b[2] * 256) + $b[3])
}

function ConvertFrom-UInt32Ip {
    param([uint32]$Value)
    return '{0}.{1}.{2}.{3}' -f (($Value -shr 24) -band 255), (($Value -shr 16) -band 255),
                                (($Value -shr 8) -band 255), ($Value -band 255)
}

function Get-CidrInfo {
    # Returns $null if the CIDR is not valid, otherwise Network / Prefix / First / Last (uint32)
    param([string]$Cidr)
    if ($Cidr -notmatch '^([\d\.]+)/(\d{1,2})$') { return $null }
    $ip = $Matches[1]; $prefix = [int]$Matches[2]
    if (-not (Test-IPv4 $ip) -or $prefix -lt 8 -or $prefix -gt 30) { return $null }
    $mask = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $prefix))
    $addr = ConvertTo-UInt32Ip $ip
    $net = [uint32]($addr -band $mask)
    $bcast = [uint32]($net + [math]::Pow(2, 32 - $prefix) - 1)
    return [pscustomobject]@{
        Network   = $net
        Prefix    = $prefix
        Broadcast = $bcast
        IsNetwork = ($addr -eq $net)
        Text      = '{0}/{1}' -f (ConvertFrom-UInt32Ip $net), $prefix
    }
}

function Test-Fqdn {
    param([string]$Value)
    if ($Value.Length -gt 253) { return $false }
    if (Test-IPv4 $Value) { return $false }
    $label = '[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    return ($Value -match "^$label(\.$label)+$")
}

function Test-Name {
    # Names of NSX / SDDC Manager objects: letters, digits, dash, underscore, dot
    param([string]$Value)
    return ($Value -match '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$')
}

# Validators used with Read-Value (return $null when OK).
# Validators built with .GetNewClosure() must not call the functions of this script directly
# (the closure runs in its own scope, where they may not be found): they call these
# scriptblocks instead.
$toUInt32 = ${function:ConvertTo-UInt32Ip}
$vIPv4 = { param($v) if (-not (Test-IPv4 $v)) { 'Not a valid IPv4 address (e.g. 172.16.44.10).' } }
$vFqdn = { param($v) if (-not (Test-Fqdn $v)) { 'Not a valid FQDN (e.g. esx05.sfo.example.local).' } }
$vName = { param($v) if (-not (Test-Name $v)) { 'Use letters, digits, ".", "-" or "_" (max 80 chars, no spaces).' } }
$vVlan = {
    param($v)
    $n = 0
    if (-not [int]::TryParse($v, [ref]$n) -or $n -lt 0 -or $n -gt 4094) { 'VLAN ID must be 0-4094.' }
}
$vCidr = {
    param($v)
    $c = Get-CidrInfo $v
    if (-not $c) { return 'Not a valid IPv4 CIDR between /8 and /30 (e.g. 172.16.44.0/24).' }
    if (-not $c.IsNetwork) { return "Host bits are set: did you mean $($c.Text)?" }
}
$vUuid = {
    param($v)
    if ($v -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        'Not a valid host ID (UUID from GET /v1/hosts, e.g. 1b6b3fd0-...-...).'
    }
}

#endregion

#region --- Questions ---

Write-Section 'VCF 9.x - vSAN stretched cluster JSON generator'
Write-Hint 'This script only builds a JSON file. Nothing is sent to VCF Operations or SDDC Manager.'
Write-Hint 'Have these ready: the AZ2 host IDs (GET /v1/hosts?status=UNASSIGNED_USEABLE),'
Write-Hint 'the vSAN witness appliance details, and the AZ2 TEP / VLAN plan if NSX overlay is used.'
Write-Hint 'Press Enter to accept the default value shown in [brackets].'

# --- 1. Domain and cluster --------------------------------------------------------------
Write-Section '1/7 Domain and cluster'
$domainIdx = Read-Choice -Prompt 'Which domain is the cluster in?' -Options @(
    'Management domain',
    'Workload domain (VI)')
$isMgmt = ($domainIdx -eq 0)
if (-not $isMgmt) {
    Write-Warn 'The default cluster of the management domain must already be stretched.'
    if (-not (Read-YesNo -Prompt 'Is the management domain default cluster already stretched?' -Default $true)) {
        Write-Host 'Stretch the management domain default cluster first, then run this script again.' -ForegroundColor Red
        return
    }
}
$clusterName = Read-Value -Prompt 'Cluster name (only used for the file name and the summary)' -Validator $vName

Write-Hint 'Reminder (VCF 9.0 docs): stretching is blocked with vSphere Supervisor enabled,'
Write-Hint 'DPU-backed hosts, vSAN storage policies shared with other clusters, or different'
Write-Hint 'L3 subnets between the AZs. AZ2 needs its own network pool and commissioned hosts.'

$az1Count = Read-Int -Prompt 'Number of hosts already in the cluster (AZ1)' -Min 2 -Max 64

# --- 2. Networking model ----------------------------------------------------------------
Write-Section '2/7 Networking model'
$useOverlay = Read-YesNo -Prompt 'Is NSX overlay (host TEPs) configured on this cluster?' -Default $true
if ($useOverlay) {
    Write-Hint 'Overlay: the JSON will contain an AZ2 network profile, uplink profile and TEP IP pool.'
} else {
    Write-Hint 'No overlay (TEP-less cluster): the JSON networkSpec only sets vtepType NO_IP.'
}
Write-Hint 'Answer yes if an NSX Edge cluster runs on this cluster (its overlay/uplink networks'
Write-Hint 'must then be stretched between the AZs).'
$edgeMultiAz = Read-YesNo -Prompt 'Does this cluster host an NSX Edge cluster?' -Default $false

# --- 3. vSphere Distributed Switches and vmnics -----------------------------------------
Write-Section '3/7 vSphere Distributed Switches and uplinks (same on every AZ2 host)'
Write-Hint 'AZ2 hosts must use the SAME vmnic -> vDS uplink mapping as the AZ1 hosts.'
Write-Hint 'Typical layouts: 1 vDS with 2 or 4 uplinks, or 2 vDS (e.g. one for management /'
Write-Hint 'vMotion / vSAN and one for NSX overlay) with 2 uplinks each.'
$vdsCount = Read-Int -Prompt 'How many vDS does the cluster use?' -Min 1 -Max 4 -Default '1'
$vdsList = @()
$usedNics = @{}
$nextNic = 0
for ($d = 1; $d -le $vdsCount; $d++) {
    Write-Host ''
    Write-Host "  vDS #$d of $vdsCount" -ForegroundColor White
    $vdsName = Read-Value -Prompt '  vDS name (as in vCenter)' -Validator {
        param($v)
        if ($v -match '^\s|\s$' -or $v.Length -gt 80) { return 'Invalid vDS name.' }
        if ($vdsList | Where-Object { $_.Name -eq $v }) { return 'This vDS is already listed.' }
    }.GetNewClosure()
    $upCount = Read-Int -Prompt "  How many uplinks on $($vdsName)?" -Min 1 -Max 8 -Default '2'
    if ($upCount -eq 1) { Write-Warn "$vdsName has a single uplink: no NIC redundancy on this vDS." }

    $nics = @()
    for ($u = 1; $u -le $upCount; $u++) {
        $upName = Read-Value -Prompt "    Uplink #$u name on $vdsName" -Default "uplink$u" -Validator {
            param($v)
            if ($v -notmatch '^[A-Za-z0-9_-]{1,40}$') { return 'Use letters, digits, "-" or "_".' }
            if ($nics | Where-Object { $_.Uplink -eq $v }) { return 'This uplink is already used on this vDS.' }
        }.GetNewClosure()
        $nic = Read-Value -Prompt "    vmnic on $upName" -Default "vmnic$nextNic" -Validator {
            param($v)
            if ($v -notmatch '^vmnic\d+$') { return 'Use the ESX name, e.g. vmnic0.' }
            if ($usedNics.ContainsKey($v)) { return "$v is already used by $($usedNics[$v])." }
        }.GetNewClosure()
        $usedNics[$nic] = "$vdsName/$upName"
        $nextNic = [int]($nic -replace '^vmnic', '') + 1
        $nics += [pscustomobject]@{ Vmnic = $nic; Uplink = $upName }
    }
    $vdsList += [pscustomobject]@{ Name = $vdsName; Nics = $nics }
}

# --- 4. AZ2 hosts -----------------------------------------------------------------------
Write-Section '4/7 Hosts to add in availability zone 2'
Write-Hint 'Host ID = "id" field of GET /v1/hosts?status=UNASSIGNED_USEABLE (VCF Operations API Explorer).'
$az2Count = Read-Int -Prompt 'Number of AZ2 hosts' -Min 1 -Max 64 -Default "$az1Count"
if ($az2Count -ne $az1Count) {
    Write-Warn "AZ1 has $az1Count hosts and AZ2 $az2Count. VCF requires the same number of hosts in each AZ."
    if (-not (Read-YesNo -Prompt 'Continue anyway?' -Default $false)) { return }
}
$az2Hosts = @()
for ($h = 1; $h -le $az2Count; $h++) {
    Write-Host ''
    Write-Host "  AZ2 host #$h" -ForegroundColor White
    $hostId = Read-Value -Prompt '  Host ID' -Validator {
        param($v)
        $e = & $vUuid $v
        if ($e) { return $e }
        if ($az2Hosts | Where-Object { $_.Id -eq $v }) { return 'This host ID is already listed.' }
    }.GetNewClosure()
    $hostFqdn = Read-Value -Prompt '  Host FQDN' -Validator {
        param($v)
        $e = & $vFqdn $v
        if ($e) { return $e }
        if ($az2Hosts | Where-Object { $_.Fqdn -eq $v }) { return 'This FQDN is already listed.' }
    }.GetNewClosure()
    $az2Hosts += [pscustomobject]@{ Id = $hostId.ToLower(); Fqdn = $hostFqdn.ToLower() }
}

# --- 5. NSX overlay for AZ2 -------------------------------------------------------------
$overlay = $null
if ($useOverlay) {
    Write-Section '5/7 NSX overlay for AZ2 (host TEPs)'
    $base = $clusterName.ToLower()

    # vDS carrying the NSX host switch
    $nsxVds = $vdsList[0]
    if ($vdsList.Count -gt 1) {
        $idx = Read-Choice -Prompt 'Which vDS carries the NSX overlay?' -Options ($vdsList | ForEach-Object { $_.Name })
        $nsxVds = $vdsList[$idx]
    }

    $npName = Read-Value -Prompt 'AZ2 network profile name' -Default "$base-az2-np01" -Validator $vName
    $upName = Read-Value -Prompt 'AZ2 uplink profile name' -Default "$base-az2-uplink-profile01" -Validator $vName
    $tVlan  = [int](Read-Value -Prompt 'AZ2 host overlay (TEP) VLAN ID' -Validator $vVlan)

    # vDS uplinks used by NSX (e.g. 1 vDS with 4 uplinks: uplink1-2 for VLAN traffic, uplink3-4 for NSX)
    $vdsUplinks = @($nsxVds.Nics | ForEach-Object { $_.Uplink })
    $nsxVdsUplinks = $vdsUplinks
    if ($vdsUplinks.Count -gt 2) {
        Write-Hint "$($nsxVds.Name) has $($vdsUplinks.Count) uplinks: $($vdsUplinks -join ', ')"
        $nsxVdsUplinks = @((Read-Value -Prompt 'vDS uplinks used by NSX, comma separated' -Default ($vdsUplinks -join ',') -Validator {
            param($v)
            $seen = @{}
            foreach ($u in ($v -split ',')) {
                $t = $u.Trim()
                if ($vdsUplinks -notcontains $t) { return "'$t' is not one of: $($vdsUplinks -join ', ')" }
                if ($seen.ContainsKey($t)) { return "'$t' is listed twice." }
                $seen[$t] = $true
            }
        }.GetNewClosure()) -split ',' | ForEach-Object { $_.Trim() })
    }

    # vDS uplink -> NSX uplink mapping
    $nsxMap = @()
    $i = 1
    foreach ($u in $nsxVdsUplinks) {
        $nsxUp = Read-Value -Prompt "  NSX uplink for vDS uplink '$u'" -Default "uplink-$i" -Validator {
            param($v)
            $e = & $vName $v
            if ($e) { return $e }
            if ($nsxMap | Where-Object { $_.NsxUplink -eq $v }) { return 'This NSX uplink is already mapped.' }
        }.GetNewClosure()
        $nsxMap += [pscustomobject]@{ VdsUplink = $u; NsxUplink = $nsxUp }
        $i++
    }
    $nsxUplinkNames = @($nsxMap | ForEach-Object { $_.NsxUplink })

    # Teaming, depending on the number of uplinks of the NSX vDS
    $vUplinkList = {
        param($v)
        $seen = @{}
        foreach ($u in ($v -split ',')) {
            $t = $u.Trim()
            if ($nsxUplinkNames -notcontains $t) { return "'$t' is not one of: $($nsxUplinkNames -join ', ')" }
            if ($seen.ContainsKey($t)) { return "'$t' is listed twice." }
            $seen[$t] = $true
        }
    }.GetNewClosure()
    if ($nsxUplinkNames.Count -eq 1) {
        Write-Hint "Single uplink on $($nsxVds.Name): teaming FAILOVER_ORDER with $($nsxUplinkNames[0]) active, no standby."
        $policy = 'FAILOVER_ORDER'
        $active = @($nsxUplinkNames[0])
        $standby = @()
    } else {
        $policies = @('LOADBALANCE_SRCID', 'FAILOVER_ORDER', 'LOADBALANCE_SRC_MAC')
        $pIdx = Read-Choice -Prompt 'Teaming policy of the uplink profile' -Options @(
            'LOADBALANCE_SRCID   (load balance source port, all uplinks active - VCF default)',
            'FAILOVER_ORDER      (active / standby)',
            'LOADBALANCE_SRC_MAC (load balance source MAC)')
        $policy = $policies[$pIdx]
        if ($policy -eq 'FAILOVER_ORDER') {
            $active = @((Read-Value -Prompt 'Active NSX uplink(s), comma separated' -Default $nsxUplinkNames[0] -Validator {
                param($v)
                $e = & $vUplinkList $v
                if ($e) { return $e }
                if (@($v -split ',').Count -ge $nsxUplinkNames.Count) { return 'Keep at least one uplink for standby, or choose LOADBALANCE_SRCID.' }
            }.GetNewClosure()) -split ',' | ForEach-Object { $_.Trim() })
            $rest = @($nsxUplinkNames | Where-Object { $active -notcontains $_ })
            $standby = @((Read-Value -Prompt 'Standby NSX uplink(s), comma separated' -Default ($rest -join ',') -Validator {
                param($v)
                $e = & $vUplinkList $v
                if ($e) { return $e }
                foreach ($u in ($v -split ',')) { if ($active -contains $u.Trim()) { return "'$($u.Trim())' is already active." } }
            }.GetNewClosure()) -split ',' | ForEach-Object { $_.Trim() })
        } else {
            $active = @((Read-Value -Prompt 'Active NSX uplinks, comma separated' -Default ($nsxUplinkNames -join ',') -Validator $vUplinkList) -split ',' | ForEach-Object { $_.Trim() })
            $standby = @()
        }
    }
    $unused = @($nsxUplinkNames | Where-Object { $active -notcontains $_ -and $standby -notcontains $_ })
    if ($unused.Count -gt 0) { Write-Warn "NSX uplink(s) not used by the teaming: $($unused -join ', ')" }

    # TEP IP pool
    Write-Hint 'Static IP pool for the AZ2 host TEPs (one IP per active uplink per host).'
    $poolName = Read-Value -Prompt 'AZ2 TEP IP pool name' -Default "$base-az2-host-ip-pool01" -Validator $vName
    $poolCidr = Read-Value -Prompt 'AZ2 TEP subnet (CIDR)' -Validator $vCidr
    $poolGw = Read-Value -Prompt 'AZ2 TEP gateway' -Validator $vIPv4
    $ranges = @()
    $poolSize = 0
    do {
        $start = Read-Value -Prompt '  Range start IP' -Validator {
            param($v)
            $e = & $vIPv4 $v
            if ($e) { return $e }
            if ($v -eq $poolGw) { return 'The range cannot contain the gateway.' }
        }.GetNewClosure()
        $end = Read-Value -Prompt '  Range end IP' -Validator {
            param($v)
            $err = & $vIPv4 $v
            if ($err) { return $err }
            $s = & $toUInt32 $start; $e = & $toUInt32 $v; $g = & $toUInt32 $poolGw
            if ($e -lt $s) { return 'End IP is lower than start IP.' }
            if ($g -ge $s -and $g -le $e) { return 'The range cannot contain the gateway.' }
            foreach ($r in $ranges) {
                if ($s -le $r.E -and $e -ge $r.S) { return 'This range overlaps a previous range.' }
            }
        }.GetNewClosure()
        $ranges += [pscustomobject]@{ Start = $start; End = $end; S = (ConvertTo-UInt32Ip $start); E = (ConvertTo-UInt32Ip $end) }
        $poolSize += ((ConvertTo-UInt32Ip $end) - (ConvertTo-UInt32Ip $start) + 1)
    } while (Read-YesNo -Prompt 'Add another IP range?' -Default $false)

    $needed = $az2Count * $active.Count
    if ($poolSize -lt $needed) {
        Write-Warn "The pool has $poolSize IPs but $az2Count hosts x $($active.Count) active uplinks need $needed."
        if (-not (Read-YesNo -Prompt 'Continue anyway?' -Default $false)) { return }
    }

    $overlay = [pscustomobject]@{
        NetworkProfile = $npName; UplinkProfile = $upName; TransportVlan = $tVlan
        Vds = $nsxVds.Name; Map = $nsxMap; Policy = $policy; Active = $active; Standby = $standby
        PoolName = $poolName; PoolCidr = $poolCidr; PoolGateway = $poolGw; Ranges = $ranges; PoolSize = $poolSize
    }
} else {
    Write-Section '5/7 NSX overlay for AZ2'
    Write-Hint 'Skipped: no overlay on this cluster.'
}

# --- 6. vSAN witness --------------------------------------------------------------------
Write-Section '6/7 vSAN witness host'
Write-Hint 'The witness appliance must already be deployed at the third site and reachable.'
$wFqdn = Read-Value -Prompt 'Witness FQDN' -Validator $vFqdn
$wIfIdx = Read-Choice -Prompt 'Which witness interface carries the vSAN (witness) traffic?' -Options @(
    'Management interface (vmk0) - vSAN traffic tagged on the management VMkernel',
    'Dedicated vSAN / witness interface (vmk1, "witnessPg" port group)') -DefaultIndex 2
$wIfLabel = 'management (vmk0)'
if ($wIfIdx -eq 1) { $wIfLabel = 'vSAN / witness (vmk1)' }
Write-Hint "Give the IP address and subnet of the witness $wIfLabel interface."
$wCidr = Read-Value -Prompt "Witness $wIfLabel subnet (CIDR)" -Validator $vCidr
$wIp = Read-Value -Prompt "Witness $wIfLabel IP address" -Validator $vIPv4

Write-Hint 'Data hosts side: witness traffic can use the vSAN VMkernel of the data hosts (shared),'
Write-Hint 'or be separated from vSAN traffic (Witness Traffic Separation, VCF examples use "false").'
$wtsShared = Read-YesNo -Prompt 'Share witness traffic with vSAN traffic on the data hosts?' -Default $false

# --- 7. Options -------------------------------------------------------------------------
Write-Section '7/7 Options'
Write-Hint 'VCF 9 licenses at the VCF Operations level, not per host: the VCF 9.0 example sets'
Write-Hint 'deployWithoutLicenseKeys to true and gives no licenseKey on the hosts.'
$noLicense = Read-YesNo -Prompt 'Deploy without license keys?' -Default $true

#endregion

#region --- Build the spec ---

$hostSpecs = @()
foreach ($h in $az2Hosts) {
    $vmNics = @()
    foreach ($vds in $vdsList) {
        foreach ($n in $vds.Nics) {
            $vmNics += [ordered]@{ id = $n.Vmnic; vdsName = $vds.Name; uplink = $n.Uplink }
        }
    }
    $hostNet = [ordered]@{}
    if ($overlay) { $hostNet.networkProfileName = $overlay.NetworkProfile }
    $hostNet.vmNics = $vmNics
    $hostSpecs += [ordered]@{ id = $h.Id; hostName = $h.Fqdn; hostNetworkSpec = $hostNet }
}

$stretch = [ordered]@{}
$stretch.hostSpecs = $hostSpecs
$stretch.witnessSpec = [ordered]@{ fqdn = $wFqdn.ToLower(); vsanIp = $wIp; vsanCidr = $wCidr }
$stretch.witnessTrafficSharedWithVsanTraffic = $wtsShared
$stretch.isEdgeClusterConfiguredForMultiAZ = $edgeMultiAz
$stretch.deployWithoutLicenseKeys = $noLicense

if (-not $overlay) {
    # TEP-less cluster (VCF 9.x): tell SDDC Manager that the AZ2 hosts get no TEP IP
    $stretch.networkSpec = [ordered]@{
        nsxClusterSpec = [ordered]@{
            overlayVtepSpec = [ordered]@{ vtepType = 'NO_IP' }
        }
    }
} else {
    $vdsToNsx = @()
    foreach ($m in $overlay.Map) { $vdsToNsx += [ordered]@{ vdsUplinkName = $m.VdsUplink; nsxUplinkName = $m.NsxUplink } }
    $poolRanges = @()
    foreach ($r in $overlay.Ranges) { $poolRanges += [ordered]@{ start = $r.Start; end = $r.End } }

    $stretch.networkSpec = [ordered]@{
        networkProfiles = @(
            [ordered]@{
                name                  = $overlay.NetworkProfile
                isDefault             = $false
                nsxtHostSwitchConfigs = @(
                    [ordered]@{
                        vdsName             = $overlay.Vds
                        uplinkProfileName   = $overlay.UplinkProfile
                        ipAddressPoolName   = $overlay.PoolName
                        vdsUplinkToNsxUplink = $vdsToNsx
                    }
                )
            }
        )
        nsxClusterSpec  = [ordered]@{
            ipAddressPoolsSpec = @(
                [ordered]@{
                    name    = $overlay.PoolName
                    subnets = @(
                        [ordered]@{
                            cidr                = $overlay.PoolCidr
                            gateway             = $overlay.PoolGateway
                            ipAddressPoolRanges = $poolRanges
                        }
                    )
                }
            )
            uplinkProfiles     = @(
                [ordered]@{
                    name          = $overlay.UplinkProfile
                    transportVlan = $overlay.TransportVlan
                    teamings      = @(
                        [ordered]@{
                            policy         = $overlay.Policy
                            activeUplinks  = @($overlay.Active)
                            standByUplinks = @($overlay.Standby)
                        }
                    )
                }
            )
        }
    }
}

$spec = [ordered]@{ clusterStretchSpec = $stretch }
$json = $spec | ConvertTo-Json -Depth 20

#endregion

#region --- Summary and output ---

Write-Section 'Summary'
$domainLabel = 'Workload domain'
if ($isMgmt) { $domainLabel = 'Management domain' }
Write-Host "  Domain / cluster      : $domainLabel / $clusterName"
Write-Host "  Hosts AZ1 / AZ2       : $az1Count / $az2Count"
foreach ($vds in $vdsList) {
    Write-Host ("  vDS                   : {0} - {1} uplink(s): {2}" -f $vds.Name, @($vds.Nics).Count,
        (($vds.Nics | ForEach-Object { '{0}={1}' -f $_.Uplink, $_.Vmnic }) -join ', '))
}
if ($overlay) {
    Write-Host "  NSX overlay           : yes - TEP VLAN $($overlay.TransportVlan), pool $($overlay.PoolCidr) ($($overlay.PoolSize) IPs), $($overlay.Policy)"
} else {
    Write-Host '  NSX overlay           : no - TEP-less cluster (vtepType NO_IP)'
}
Write-Host "  Edge cluster multi-AZ : $edgeMultiAz"
Write-Host "  Witness               : $wFqdn - $wIp ($wCidr) on $wIfLabel"
Write-Host "  Witness traffic shared: $wtsShared"
Write-Host ''
Write-Host $json

if (-not $OutputPath) {
    $OutputPath = Join-Path -Path (Get-Location).Path -ChildPath ("stretch-{0}-{1}.json" -f $clusterName, (Get-Date -Format 'yyyyMMdd-HHmmss'))
}

if ($PSCmdlet.ShouldProcess($OutputPath, 'Write stretch cluster JSON')) {
    # UTF-8 without BOM: some REST clients reject a BOM in a JSON body
    $full = [System.IO.Path]::GetFullPath($OutputPath)
    [System.IO.File]::WriteAllText($full, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ''
    Write-Host "JSON written to $full" -ForegroundColor Green
}

Write-Section 'Next steps (VCF Operations > Developer Center > APIs & SDKs > SDDC Manager API Explorer)'
Write-Host '  0. Select the VCF instance that contains the cluster'
Write-Host '  1. GET  /v1/clusters                  -> note the "id" of the cluster'
Write-Host '  2. POST /v1/clusters/{id}/validations -> body = this JSON, wait for SUCCEEDED'
Write-Host '  3. PATCH /v1/clusters/{id}            -> body = this JSON'
Write-Host '  4. Follow the task in VCF Operations > Fleet Management > Tasks'

#endregion

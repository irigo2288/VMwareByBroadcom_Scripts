<#
.SYNOPSIS
    Creates DYNAMIC custom groups in VCF Operations based on the value of a vCenter
    custom attribute set on VMs.

.DESCRIPTION
    - One group per code (e.g. attribute "Application" = "SAP CRM" -> groups "CA-Application-SAP"
      and "CA-Application-CRM"); codes are separated by spaces (-Separator parameter).
    - Default group rule: -Operator TOKEN = the code must be a whole item of the list
      (group "AB1" does NOT pick up VMs tagged "AB12"). The script builds 4 OR'ed rules with
      standard operators: EQ <code> | STARTS_WITH "<code> " | ENDS_WITH " <code>"
      | CONTAINS " <code> " (literal delimiter -Delimiter, space by default).
      Other values: REGEX (a single regex rule built from -Separator), or any VCF Operations
      operator (CONTAINS, EQ, STARTS_WITH...) applied to the code as is.
    - Membership by property rule + autoResolveMembership = true
      => future VMs with the same value join the group automatically.
    - Idempotent: an existing group (same name) is skipped, unless -UpdateExisting is used:
      its rules are then replaced by the computed rules when they differ
      (manual includes/excludes and group properties are kept).
    - Clean group names: "<Prefix>-<Attribute>-<code>", spaces and special characters
      replaced by "_", doubled "_" and "-" merged. When two codes give the same name, a
      warning is shown and only the first one is processed.
    - Configurable member object type: vCenter VMs (VMWARE / VirtualMachine, default)
      or VMs of another adapter, e.g. "Virtual Machine (aggregated)" of the Aggregator Adapter.
    - Runs on Windows PowerShell 5.1 and PowerShell 7+.

    MODES
      (default)           create the groups (-Values or -Discover)
      -ListAuthSources    list the authentication sources and exit
      -ListResourceKinds  list the object types (filter with -Filter) and exit
      -ShowProperties     show the properties of one VM of the chosen type that contain -Attribute

.PARAMETER OpsHost
    FQDN or IP of the VCF Operations node.
.PARAMETER Credential
    VCF Operations account. Prompted for if not given (not used with -VidbToken).
    "DOMAIN\user" is reduced to "user": use -AuthSource, or user@domain.
.PARAMETER AuthSource
    NAME of the authentication source in VCF Operations (not the AD domain).
    List them with -ListAuthSources.
.PARAMETER VidbToken
    VCF 9 with VCF SSO / VIDB: VIDB access token, used instead of -Credential.
.PARAMETER Attribute
    Name of the vCenter custom attribute.
.PARAMETER Values
    Codes to create a group for (comma-separated). Exclusive with -Discover.
.PARAMETER Discover
    Discover the codes from the attribute values found on the VMs. Exclusive with -Values.
.PARAMETER VmAdapterKind
    Adapter kind of the member objects. Default: VMWARE.
.PARAMETER VmResourceKind
    Resource kind of the member objects. Default: VirtualMachine.
.PARAMETER PropertyKey
    Property key that holds the attribute value.
    Default: summary|customTag:<Attribute>|customTagValue
.PARAMETER GroupKind
    Custom group type: Environment (default), Function, or a custom group type.
.PARAMETER Prefix
    Group name prefix. Default: CA.
.PARAMETER Operator
    TOKEN (default, exact code in the list), REGEX, or any VCF Operations operator
    (CONTAINS, EQ, STARTS_WITH...).
.PARAMETER Separator
    Regex that separates the codes in the attribute value. Default: \s+ (one or more spaces).
.PARAMETER Delimiter
    Literal separator used by the TOKEN rules. Default: one space.
.PARAMETER UpdateExisting
    Update the rules of groups that already exist when they differ from the computed rules.
.PARAMETER ListAuthSources
    List the authentication sources and exit.
.PARAMETER ListResourceKinds
    List the adapter kinds / resource kinds and exit.
.PARAMETER Filter
    Filter (regex) for -ListResourceKinds, e.g. aggreg.
.PARAMETER ShowProperties
    Show the properties containing -Attribute on the first VM of the chosen type that has one.
.PARAMETER SkipCertificateCheck
    Accept self-signed certificates.

.EXAMPLE
    # vCenter VMs, dry run
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops.example.local -Attribute Application -Discover -WhatIf

.EXAMPLE
    # Groups for specific codes only, Active Directory account
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops.example.local -AuthSource CORP-AD `
        -Attribute Application -Values SAP,CRM -WhatIf

.EXAMPLE
    # Fix groups created with the old CONTAINS rule (switch to TOKEN)
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops.example.local -Attribute Application -Discover -UpdateExisting -WhatIf

.EXAMPLE
    # 1) find the keys of the "Virtual Machine (aggregated)" type
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.example.local -ListResourceKinds -Filter aggreg

    # 2) find the property key of the custom attribute on that type
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.example.local -Attribute Application `
        -VmAdapterKind <AdapterKey> -VmResourceKind <ResourceKindKey> -ShowProperties

    # 3) create the groups
    .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.example.local -Attribute Application -Discover `
        -VmAdapterKind <AdapterKey> -VmResourceKind <ResourceKindKey> -PropertyKey '<key>' -WhatIf

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.1.1
    Changelog:
      1.1.1 (2026-12-15) - Documentation: help, comments and console messages translated to
                           English; .PARAMETER help added; author and changelog added.
                           No change to the groups or rules created.
      1.1.0 (2026-12-14) - Default rule TOKEN (exact code match, "AB1" no longer matches "AB12"),
                           -Delimiter, -UpdateExisting, clean group names, name collision check.
      1.0.0 (2026-12-14) - First version: dynamic custom groups from a vCenter custom attribute,
                           multi-code values, standard or aggregated VMs, local / AD / VIDB login.

    Requires Windows PowerShell 5.1 or PowerShell 7+. No module needed (VCF Operations
    Suite API called with Invoke-RestMethod).
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $OpsHost,
    [pscredential] $Credential,
    [string] $AuthSource,                  # NAME of the auth source in Ops (not the domain)
    [string] $VidbToken,                   # VCF 9 + VCF SSO/VIDB: VIDB access token

    [string]   $Attribute,                 # vCenter custom attribute name
    [string[]] $Values,                    # values to create a group for
    [switch]   $Discover,                  # or: discover the values on the VMs

    # Member object type
    [string] $VmAdapterKind  = 'VMWARE',
    [string] $VmResourceKind = 'VirtualMachine',
    [string] $PropertyKey,                 # default: summary|customTag:<Attribute>|customTagValue

    # Created group
    [string] $GroupKind = 'Environment',   # Environment, Function, or a custom type
    [string] $Prefix    = 'CA',
    [string] $Operator  = 'TOKEN',         # TOKEN (default, exact code in the list), REGEX, CONTAINS, EQ...
    [string] $Separator = '\s+',           # regex that splits the codes in the attribute (default: space(s))
    [string] $Delimiter = ' ',             # literal separator used by the TOKEN rules
    [switch] $UpdateExisting,              # update the rules of existing groups

    # Utility modes
    [switch] $ListAuthSources,
    [switch] $ListResourceKinds,
    [string] $Filter,                      # filter for -ListResourceKinds (e.g. aggreg)
    [switch] $ShowProperties,

    [switch] $SkipCertificateCheck
)

$ErrorActionPreference = 'Stop'
$Base = 'https://{0}/suite-api/api' -f $OpsHost

# --- Parameter validation ----------------------------------------------------
$createMode = -not ($ListAuthSources -or $ListResourceKinds -or $ShowProperties)
if (($createMode -or $ShowProperties) -and -not $Attribute) {
    throw "The -Attribute parameter is required for this mode."
}
if ($createMode -and -not ($Values -or $Discover)) {
    throw "Specify -Values <v1>,<v2> or -Discover."
}
if ($createMode -and $Values -and $Discover) {
    throw "-Values and -Discover cannot be used together."
}
if (-not $PropertyKey -and $Attribute) {
    $PropertyKey = "summary|customTag:$Attribute|customTagValue"
}
$Operator = $Operator.ToUpperInvariant()
if ($Operator -eq 'TOKEN' -and -not $Delimiter) {
    throw "-Delimiter cannot be empty with -Operator TOKEN."
}

# --- TLS handling (self-signed certificates) --------------------------------
$irmExtra = @{}
if ($SkipCertificateCheck) {
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $irmExtra.SkipCertificateCheck = $true
    } else {
        if (-not ('TrustAllCertsPolicy' -as [type])) {
            Add-Type @"
using System.Net; using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint s, X509Certificate c, WebRequest r, int p) { return true; }
}
"@
        }
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
    }
}
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

function Invoke-Ops {
    param([string]$Method, [string]$Path, $Body, [hashtable]$Query)
    $uri = "$Base$Path"
    if ($Query) {
        # Array values give a repeated parameter (?resourceId=a&resourceId=b)
        $qs = ($Query.GetEnumerator() | ForEach-Object {
            $k = $_.Key
            foreach ($val in @($_.Value)) { '{0}={1}' -f $k, [uri]::EscapeDataString([string]$val) }
        }) -join '&'
        $uri = "$uri`?$qs"
    }
    $p = @{ Method = $Method; Uri = $uri; Headers = $script:Headers
            ContentType = 'application/json' } + $irmExtra
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 20) }
    try { Invoke-RestMethod @p }
    catch {
        $detail = $_.ErrorDetails.Message
        if (-not $detail -and $_.Exception.Response) {
            try {
                $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())
                $detail = $sr.ReadToEnd()
            } catch { }
        }
        throw "$Method $Path failed: $($_.Exception.Message)`n$detail"
    }
}

function Get-VmIds {
    $ids = New-Object System.Collections.Generic.List[string]
    $page = 0
    do {
        $r = Invoke-Ops -Method Get -Path '/resources' -Query @{
            resourceKind = $VmResourceKind; adapterKind = $VmAdapterKind
            page = $page; pageSize = 1000 }
        $batch = @($r.resourceList | ForEach-Object { $_.identifier })
        foreach ($id in $batch) { $ids.Add($id) }
        $page++
    } while ($batch.Count -gt 0 -and $ids.Count -lt $r.pageInfo.totalCount)
    return ,$ids
}

function Get-PropertiesBulk {
    param([System.Collections.Generic.List[string]] $Ids)
    # GET /resources/properties?resourceId=... (batches of 50 to limit the URL length)
    for ($i = 0; $i -lt $Ids.Count; $i += 50) {
        $chunk = $Ids.GetRange($i, [Math]::Min(50, $Ids.Count - $i))
        $r = Invoke-Ops -Method Get -Path '/resources/properties' -Query @{ resourceId = @($chunk) }
        foreach ($vm in $r.resourcePropertiesList) { $vm }
    }
}

function Get-CleanName {
    # Keeps letters, digits, '.', '_' and '-'; anything else (spaces, / \ : * ? ...) becomes '_'
    param([string] $Text)
    $t = ([string]$Text).Trim() -replace '[^\p{L}\p{N}._-]+', '_'
    $t = $t -replace '_{2,}', '_' -replace '-{2,}', '-'
    return $t.Trim('_', '-', '.')
}

function New-GroupRules {
    # Membership rules for one code. Several rules = OR; several conditions in one rule = AND
    param([string] $Code)
    $conds = switch ($Operator) {
        'TOKEN' {
            # The code must be a whole item of the list: "AB1" does not match "AB12"
            [pscustomobject]@{ Op = 'EQ';          Val = $Code }
            [pscustomobject]@{ Op = 'STARTS_WITH'; Val = "$Code$Delimiter" }
            [pscustomobject]@{ Op = 'ENDS_WITH';   Val = "$Delimiter$Code" }
            [pscustomobject]@{ Op = 'CONTAINS';    Val = "$Delimiter$Code$Delimiter" }
        }
        'REGEX' {
            # Fully anchored: works whether the engine does a "matches" or a "find"
            $c = [regex]::Escape($Code)
            [pscustomobject]@{ Op = 'REGEX'; Val = "^(.*$Separator)?$c($Separator.*)?$" }
        }
        default {
            [pscustomobject]@{ Op = $Operator; Val = $Code }
        }
    }
    foreach ($c in @($conds)) {
        @{
            resourceKindKey        = @{ resourceKind = $VmResourceKind; adapterKind = $VmAdapterKind }
            propertyConditionRules = @(@{ key = $PropertyKey; stringValue = $c.Val; compareOperator = $c.Op })
        }
    }
}

function Get-RuleSignature {
    # Stable text form of a rule set, to compare the existing rules with the computed ones
    param($Rules)
    $sigs = foreach ($r in @($Rules)) {
        if ($null -eq $r) { continue }
        $rk = $r.resourceKindKey
        $conds = @(foreach ($p in @($r.propertyConditionRules)) {
            if ($null -ne $p) { '{0}|{1}|{2}' -f $p.key, $p.compareOperator, $p.stringValue }
        }) | Sort-Object -CaseSensitive
        # Any other condition (stat, name, relationship, tag) makes the rule different
        $other = 0
        foreach ($n in 'statConditionRules', 'resourceNameConditionRules',
                       'relationshipConditionRules', 'resourceTagConditionRules') {
            $other += @($r.$n | Where-Object { $null -ne $_ }).Count
        }
        '{0}/{1}:{2}#{3}' -f $rk.adapterKind, $rk.resourceKind, ($conds -join '&'), $other
    }
    return (@($sigs) | Sort-Object -CaseSensitive) -join ' || '
}

$script:Headers = @{ Accept = 'application/json' }

# --- Mode: authentication sources (can work without a token) ---------------
if ($ListAuthSources) {
    (Invoke-Ops -Method Get -Path '/auth/sources').sources |
        Select-Object name, @{n = 'type'; e = { $_.sourceType.id } }, id | Format-Table -AutoSize
    return
}

# --- Authentication ---------------------------------------------------------
$useOpsToken = -not $VidbToken
if ($VidbToken) {
    $script:Headers.Authorization = "VIDBToken $VidbToken"
} else {
    if (-not $Credential) { $Credential = Get-Credential -Message 'VCF Operations account' }
    $user = $Credential.UserName
    # "DOMAIN\user" is not accepted: keep only "user" (otherwise use user@domain)
    if ($user -match '^[^\\]+\\(.+)$') { $user = $Matches[1] }
    $auth = @{ username = $user; password = $Credential.GetNetworkCredential().Password }
    if ($AuthSource) { $auth.authSource = $AuthSource }
    Write-Verbose "Login '$user' on source '$AuthSource'"
    $token = (Invoke-Ops -Method Post -Path '/auth/token/acquire' -Body $auth).token
    $script:Headers.Authorization = "OpsToken $token"
}

try {
    # --- Mode: object types ---------------------------------------------------
    if ($ListResourceKinds) {
        $rows = foreach ($ak in (Invoke-Ops -Method Get -Path '/adapterkinds').'adapter-kind') {
            $rks = (Invoke-Ops -Method Get -Path "/adapterkinds/$([uri]::EscapeDataString($ak.key))/resourcekinds").'resource-kind'
            foreach ($rk in $rks) {
                [pscustomobject]@{ AdapterKind = $ak.key; ResourceKind = $rk.key; Name = $rk.name }
            }
        }
        if ($Filter) {
            $rows = $rows | Where-Object {
                $_.AdapterKind -match $Filter -or $_.ResourceKind -match $Filter -or $_.Name -match $Filter }
        }
        $rows | Sort-Object AdapterKind, ResourceKind | Format-Table -AutoSize
        return
    }

    # --- Mode: properties of one VM of the chosen type -------------------------
    if ($ShowProperties) {
        $ids = Get-VmIds
        Write-Host "$($ids.Count) object(s) $VmAdapterKind/$VmResourceKind found."
        if ($ids.Count -eq 0) { return }
        # Look for the first VM that has a property containing the attribute name
        foreach ($vm in (Get-PropertiesBulk -Ids $ids)) {
            $hits = @($vm.property | Where-Object { $_.name -match [regex]::Escape($Attribute) })
            if ($hits.Count) {
                Write-Host "VM $($vm.resourceId) - properties containing '$Attribute':"
                $hits | Select-Object name, value | Format-Table -AutoSize
                Write-Host "=> Use the value of the 'name' column with -PropertyKey"
                return
            }
        }
        Write-Warning "No property containing '$Attribute' on these objects."
        return
    }

    # --- Mode: group creation -------------------------------------------------
    Write-Host "Members: $VmAdapterKind / $VmResourceKind"
    Write-Host "Property used: $PropertyKey"

    if ($Discover) {
        $ids = Get-VmIds
        $found = @{}
        $candidates = @{}
        foreach ($vm in (Get-PropertiesBulk -Ids $ids)) {
            foreach ($prop in $vm.property) {
                $val = ([string]$prop.value).Trim()
                if ($prop.name -eq $PropertyKey) {
                    # An attribute can hold several codes: "ABC123 DEF456" -> ABC123, DEF456
                    foreach ($code in ($val -split $Separator)) {
                        $code = $code.Trim()
                        if ($code) { $found[$code] = $true }
                    }
                } elseif ($prop.name -match [regex]::Escape($Attribute)) {
                    $candidates[$prop.name] = $true
                }
            }
        }
        $Values = @($found.Keys | Sort-Object)
        Write-Host "$($ids.Count) object(s) checked, $($Values.Count) distinct code(s) found."
        if (-not $Values.Count -and $candidates.Count) {
            Write-Warning "Key '$PropertyKey' not found, but these properties contain '$Attribute':"
            $candidates.Keys | ForEach-Object { Write-Host "   $_" }
            Write-Warning "Run again with -PropertyKey '<one of these keys>'."
            return
        }
    }

    # Normalize the codes: split on -Separator, trim, drop empty values and duplicates
    $Values = @($Values | ForEach-Object { [string]$_ -split $Separator } |
        ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique -CaseSensitive)
    if (-not $Values) { Write-Warning "No value to process."; return }

    # CONTAINS is a substring match: code "AB1" also matches "AB12".
    if ($Operator -eq 'CONTAINS') {
        foreach ($a in $Values) {
            $over = @($Values | Where-Object { $_ -ne $a -and $_ -like "*$a*" })
            if ($over.Count) {
                Write-Warning "The group of code '$a' will also contain the VMs of codes: $($over -join ', ') (use -Operator TOKEN)"
            }
        }
    }
    Write-Host "Rule: $Operator"

    $seenNames = @{}   # case-insensitive: detects collisions after name cleaning
    $stats = [ordered]@{ created = 0; updated = 0; unchanged = 0; skipped = 0 }

    foreach ($v in $Values) {
        $name = @(@($Prefix, $Attribute, $v) | ForEach-Object { Get-CleanName $_ } | Where-Object { $_ }) -join '-'
        if ($seenNames.ContainsKey($name)) {
            Write-Warning "Code '$v' skipped: name '$name' already used by code '$($seenNames[$name])'."
            $stats.skipped++
            continue
        }
        $seenNames[$name] = $v
        $rules = @(New-GroupRules -Code $v)
        $desc  = "$VmResourceKind : $PropertyKey $Operator '$v'"

        $existing = Invoke-Ops -Method Get -Path '/resources' -Query @{
            name = $name; resourceKind = $GroupKind; adapterKind = 'Container' }
        $match = @($existing.resourceList | Where-Object { $_.resourceKey.name -eq $name }) | Select-Object -First 1

        if ($match) {
            if (-not $UpdateExisting) {
                Write-Host "[skip]  $name already exists (use -UpdateExisting to update its rule)" -ForegroundColor DarkGray
                $stats.skipped++
                continue
            }
            $grp = Invoke-Ops -Method Get -Path "/resources/groups/$($match.identifier)"
            $md  = $grp.membershipDefinition
            if ((Get-RuleSignature $md.rules) -ceq (Get-RuleSignature $rules)) {
                Write-Host "[ok]    $name rule already up to date" -ForegroundColor DarkGray
                $stats.unchanged++
                continue
            }
            Write-Verbose "Old rule: $(Get-RuleSignature $md.rules)"
            Write-Verbose "New rule: $(Get-RuleSignature $rules)"
            $body = @{
                id                    = $(if ($grp.id) { $grp.id } else { $match.identifier })
                resourceKey           = $grp.resourceKey
                autoResolveMembership = $true
                membershipDefinition  = @{
                    includedResources         = @($md.includedResources | Where-Object { $null -ne $_ })
                    excludedResources         = @($md.excludedResources | Where-Object { $null -ne $_ })
                    'custom-group-properties' = @($md.'custom-group-properties' | Where-Object { $null -ne $_ })
                    rules                     = $rules
                }
            }
            if ($grp.policy) { $body.policy = $grp.policy }
            if ($PSCmdlet.ShouldProcess($name, "Update the custom group rule ($desc)")) {
                Invoke-Ops -Method Put -Path '/resources/groups' -Body $body | Out-Null
                Write-Host "[upd]   $name  id=$($body.id)" -ForegroundColor Yellow
            }
            $stats.updated++
            continue
        }

        $body = @{
            resourceKey = @{ name = $name; adapterKindKey = 'Container'; resourceKindKey = $GroupKind }
            autoResolveMembership = $true
            membershipDefinition = @{
                includedResources         = @()
                excludedResources         = @()
                'custom-group-properties' = @()
                rules                     = $rules
            }
        }

        if ($PSCmdlet.ShouldProcess($name, "Create custom group ($desc)")) {
            $res = Invoke-Ops -Method Post -Path '/resources/groups' -Body $body
            Write-Host "[new]   $name  id=$($res.id)" -ForegroundColor Green
        }
        $stats.created++
    }
    $mode = if ($WhatIfPreference) { 'Summary (-WhatIf simulation)' } else { 'Summary' }
    Write-Host ("{4}: {0} created, {1} updated, {2} already up to date, {3} skipped" -f
        $stats.created, $stats.updated, $stats.unchanged, $stats.skipped, $mode)
}
finally {
    if ($useOpsToken) {
        try { Invoke-Ops -Method Post -Path '/auth/token/release' | Out-Null } catch { }
    }
}

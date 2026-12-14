<#
.SYNOPSIS
  Cree dans VCF Operations des Custom Groups DYNAMIQUES bases sur la valeur
  d'un Custom Attribute vCenter positionne sur les VMs.

.DESCRIPTION
  - Un groupe par code (ex: attribut "Application" = "SAP CRM" -> groupes "CA-Application-SAP"
    et "CA-Application-CRM") ; les codes sont separes par un espace (parametre -Separator)
  - Regle de groupe en CONTAINS <code> par defaut (parametre -Operator)
  - Membership par regle de propriete + autoResolveMembership = true
    => les futures VMs avec la meme valeur entrent automatiquement dans le groupe
  - Idempotent : un groupe deja existant (meme nom) est ignore
  - Type d'objet parametrable : VM vCenter classiques (VMWARE / VirtualMachine, par defaut)
    ou VMs d'un autre adaptateur, par ex. "Virtual Machine (aggregated)" de l'Aggregator Adapter
  - Compatible Windows PowerShell 5.1 et PowerShell 7+

  MODES
    (defaut)            creation des groupes (-Values ou -Discover)
    -ListAuthSources    liste les sources d'authentification et quitte
    -ListResourceKinds  liste les types d'objets (filtre avec -Filter) et quitte
    -ShowProperties     affiche les proprietes d'une VM du type choisi contenant -Attribute

.EXAMPLE
  # VMs vCenter classiques
  .\New-VcfOpsCustomGroups.ps1 -OpsHost ops.lab.local -Attribute Application -Discover -WhatIf

.EXAMPLE
  # 1) trouver les cles du type "Virtual Machine (aggregated)"
  .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.lab.local -ListResourceKinds -Filter aggreg

  # 2) trouver la cle de propriete du custom attribute sur ce type
  .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.lab.local -Attribute Application `
      -VmAdapterKind <AdapterKey> -VmResourceKind <ResourceKindKey> -ShowProperties

  # 3) creer les groupes
  .\New-VcfOpsCustomGroups.ps1 -OpsHost ops-agg.lab.local -Attribute Application -Discover `
      -VmAdapterKind <AdapterKey> -VmResourceKind <ResourceKindKey> -PropertyKey '<cle>' -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $OpsHost,
    [pscredential] $Credential,
    [string] $AuthSource,                  # NOM de la source d'auth dans Ops (pas le domaine)
    [string] $VidbToken,                   # VCF 9 + VCF SSO/VIDB : access token VIDB

    [string]   $Attribute,                 # nom du Custom Attribute vCenter
    [string[]] $Values,                    # valeurs pour lesquelles creer un groupe
    [switch]   $Discover,                  # ou : decouvrir les valeurs sur les VMs

    # Type d'objet membre du groupe
    [string] $VmAdapterKind  = 'VMWARE',
    [string] $VmResourceKind = 'VirtualMachine',
    [string] $PropertyKey,                 # par defaut : summary|customTag:<Attribute>|customTagValue

    # Groupe cree
    [string] $GroupKind = 'Environment',   # Environment, Function, ou un type perso
    [string] $Prefix    = 'CA',
    [string] $Operator  = 'CONTAINS',      # CONTAINS (defaut, attribut multi-codes), EQ, STARTS_WITH...
    [string] $Separator = '\s+',           # regex de separation des codes dans l'attribut (defaut : espace(s))

    # Modes utilitaires
    [switch] $ListAuthSources,
    [switch] $ListResourceKinds,
    [string] $Filter,                      # filtre pour -ListResourceKinds (ex: aggreg)
    [switch] $ShowProperties,

    [switch] $SkipCertificateCheck
)

$ErrorActionPreference = 'Stop'
$Base = 'https://{0}/suite-api/api' -f $OpsHost

# --- Validation des parametres ----------------------------------------------
$createMode = -not ($ListAuthSources -or $ListResourceKinds -or $ShowProperties)
if (($createMode -or $ShowProperties) -and -not $Attribute) {
    throw "Le parametre -Attribute est obligatoire pour ce mode."
}
if ($createMode -and -not ($Values -or $Discover)) {
    throw "Indique -Values <v1>,<v2> ou -Discover."
}
if ($createMode -and $Values -and $Discover) {
    throw "-Values et -Discover sont exclusifs."
}
if (-not $PropertyKey -and $Attribute) {
    $PropertyKey = "summary|customTag:$Attribute|customTagValue"
}

# --- Gestion TLS (certificats auto-signes) ----------------------------------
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
        # Les valeurs tableau donnent un parametre repete (?resourceId=a&resourceId=b)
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
        throw "$Method $Path a echoue : $($_.Exception.Message)`n$detail"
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
    # GET /resources/properties?resourceId=... (lots de 50 pour limiter la longueur d'URL)
    for ($i = 0; $i -lt $Ids.Count; $i += 50) {
        $chunk = $Ids.GetRange($i, [Math]::Min(50, $Ids.Count - $i))
        $r = Invoke-Ops -Method Get -Path '/resources/properties' -Query @{ resourceId = @($chunk) }
        foreach ($vm in $r.resourcePropertiesList) { $vm }
    }
}

$script:Headers = @{ Accept = 'application/json' }

# --- Mode : sources d'authentification (peut marcher sans token) ------------
if ($ListAuthSources) {
    (Invoke-Ops -Method Get -Path '/auth/sources').sources |
        Select-Object name, @{n = 'type'; e = { $_.sourceType.id } }, id | Format-Table -AutoSize
    return
}

# --- Authentification -------------------------------------------------------
$useOpsToken = -not $VidbToken
if ($VidbToken) {
    $script:Headers.Authorization = "VIDBToken $VidbToken"
} else {
    if (-not $Credential) { $Credential = Get-Credential -Message 'Compte VCF Operations' }
    $user = $Credential.UserName
    # "DOMAINE\user" n'est pas accepte : on garde seulement "user" (sinon utiliser user@domaine)
    if ($user -match '^[^\\]+\\(.+)$') { $user = $Matches[1] }
    $auth = @{ username = $user; password = $Credential.GetNetworkCredential().Password }
    if ($AuthSource) { $auth.authSource = $AuthSource }
    Write-Verbose "Login '$user' sur la source '$AuthSource'"
    $token = (Invoke-Ops -Method Post -Path '/auth/token/acquire' -Body $auth).token
    $script:Headers.Authorization = "OpsToken $token"
}

try {
    # --- Mode : types d'objets ------------------------------------------------
    if ($ListResourceKinds) {
        $rows = foreach ($ak in (Invoke-Ops -Method Get -Path '/adapterkinds').'adapter-kind') {
            $rks = (Invoke-Ops -Method Get -Path "/adapterkinds/$([uri]::EscapeDataString($ak.key))/resourcekinds").'resource-kind'
            foreach ($rk in $rks) {
                [pscustomobject]@{ AdapterKind = $ak.key; ResourceKind = $rk.key; Nom = $rk.name }
            }
        }
        if ($Filter) {
            $rows = $rows | Where-Object {
                $_.AdapterKind -match $Filter -or $_.ResourceKind -match $Filter -or $_.Nom -match $Filter }
        }
        $rows | Sort-Object AdapterKind, ResourceKind | Format-Table -AutoSize
        return
    }

    # --- Mode : proprietes d'une VM du type choisi ---------------------------
    if ($ShowProperties) {
        $ids = Get-VmIds
        Write-Host "$($ids.Count) objet(s) $VmAdapterKind/$VmResourceKind trouve(s)."
        if ($ids.Count -eq 0) { return }
        # On cherche la premiere VM qui expose une propriete contenant le nom de l'attribut
        foreach ($vm in (Get-PropertiesBulk -Ids $ids)) {
            $hits = @($vm.property | Where-Object { $_.name -match [regex]::Escape($Attribute) })
            if ($hits.Count) {
                Write-Host "VM $($vm.resourceId) - proprietes contenant '$Attribute' :"
                $hits | Select-Object name, value | Format-Table -AutoSize
                Write-Host "=> Utilise la valeur de la colonne 'name' avec -PropertyKey"
                return
            }
        }
        Write-Warning "Aucune propriete contenant '$Attribute' sur ces objets."
        return
    }

    # --- Mode : creation des groupes -----------------------------------------
    Write-Host "Membres : $VmAdapterKind / $VmResourceKind"
    Write-Host "Propriete utilisee : $PropertyKey"

    if ($Discover) {
        $ids = Get-VmIds
        $found = @{}
        $candidates = @{}
        foreach ($vm in (Get-PropertiesBulk -Ids $ids)) {
            foreach ($prop in $vm.property) {
                $val = ([string]$prop.value).Trim()
                if ($prop.name -eq $PropertyKey) {
                    # Un attribut peut contenir plusieurs codes : "ABC123 DEF456" -> ABC123, DEF456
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
        Write-Host "$($ids.Count) objet(s) analyse(s), $($Values.Count) code(s) distinct(s) trouve(s)."
        if (-not $Values.Count -and $candidates.Count) {
            Write-Warning "La cle '$PropertyKey' est absente, mais ces proprietes contiennent '$Attribute' :"
            $candidates.Keys | ForEach-Object { Write-Host "   $_" }
            Write-Warning "Relance avec -PropertyKey '<une de ces cles>'."
            return
        }
    }

    if (-not $Values) { Write-Warning "Aucune valeur a traiter."; return }

    # CONTAINS est une recherche de sous-chaine : le code "AB1" matche aussi "AB12".
    if ($Operator -eq 'CONTAINS') {
        foreach ($a in $Values) {
            $over = @($Values | Where-Object { $_ -ne $a -and $_ -like "*$a*" })
            if ($over.Count) {
                Write-Warning "Le groupe du code '$a' contiendra aussi les VMs des codes : $($over -join ', ')"
            }
        }
    }

    foreach ($v in $Values) {
        $name = "$Prefix-$Attribute-$v"

        $existing = Invoke-Ops -Method Get -Path '/resources' -Query @{
            name = $name; resourceKind = $GroupKind; adapterKind = 'Container' }
        if ($existing.resourceList | Where-Object { $_.resourceKey.name -eq $name }) {
            Write-Host "[skip]  $name existe deja" -ForegroundColor DarkGray
            continue
        }

        $body = @{
            resourceKey = @{ name = $name; adapterKindKey = 'Container'; resourceKindKey = $GroupKind }
            autoResolveMembership = $true
            membershipDefinition = @{
                includedResources         = @()
                excludedResources         = @()
                'custom-group-properties' = @()
                rules = @(@{
                    resourceKindKey = @{ resourceKind = $VmResourceKind; adapterKind = $VmAdapterKind }
                    propertyConditionRules = @(@{
                        key = $PropertyKey; stringValue = $v; compareOperator = $Operator })
                })
            }
        }

        if ($PSCmdlet.ShouldProcess($name, "Creer custom group ($VmResourceKind : $PropertyKey $Operator '$v')")) {
            $res = Invoke-Ops -Method Post -Path '/resources/groups' -Body $body
            Write-Host "[cree]  $name  id=$($res.id)" -ForegroundColor Green
        }
    }
}
finally {
    if ($useOpsToken) {
        try { Invoke-Ops -Method Post -Path '/auth/token/release' | Out-Null } catch { }
    }
}

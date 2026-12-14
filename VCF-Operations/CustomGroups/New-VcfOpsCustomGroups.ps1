<#
.SYNOPSIS
  Cree dans VCF Operations des Custom Groups DYNAMIQUES bases sur la valeur
  d'un Custom Attribute vCenter positionne sur les VMs.

.DESCRIPTION
  - Un groupe par code (ex: attribut "Application" = "SAP CRM" -> groupes "CA-Application-SAP"
    et "CA-Application-CRM") ; les codes sont separes par un espace (parametre -Separator)
  - Regle de groupe par defaut : -Operator TOKEN = le code doit etre un element entier de la
    liste (le groupe "AB1" ne prend PAS les VMs "AB12"). Le script genere 4 regles en OU,
    avec des operateurs standards : EQ <code> | STARTS_WITH "<code> " | ENDS_WITH " <code>"
    | CONTAINS " <code> " (separateur litteral -Delimiter, espace par defaut)
    Autres valeurs : REGEX (une seule regle regex construite a partir de -Separator),
    ou tout operateur Ops (CONTAINS, EQ, STARTS_WITH...) applique tel quel au code
  - Membership par regle de propriete + autoResolveMembership = true
    => les futures VMs avec la meme valeur entrent automatiquement dans le groupe
  - Idempotent : un groupe deja existant (meme nom) est ignore, sauf avec -UpdateExisting :
    ses regles sont alors remplacees par les regles calculees si elles different
    (les inclusions/exclusions manuelles et les proprietes du groupe sont conservees)
  - Noms de groupe nettoyes : "<Prefix>-<Attribute>-<code>", espaces et caracteres speciaux
    remplaces par "_", "_" et "-" en double fusionnes. Deux codes qui donnent le meme nom
    sont signales et seul le premier est traite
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
  # Corriger les groupes crees avec l'ancienne regle CONTAINS (passage en TOKEN)
  .\New-VcfOpsCustomGroups.ps1 -OpsHost ops.lab.local -Attribute Application -Discover -UpdateExisting -WhatIf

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
    [string] $Operator  = 'TOKEN',         # TOKEN (defaut, code exact dans la liste), REGEX, CONTAINS, EQ...
    [string] $Separator = '\s+',           # regex de separation des codes dans l'attribut (defaut : espace(s))
    [string] $Delimiter = ' ',             # separateur litteral utilise par les regles TOKEN
    [switch] $UpdateExisting,              # met a jour les regles des groupes deja existants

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
$Operator = $Operator.ToUpperInvariant()
if ($Operator -eq 'TOKEN' -and -not $Delimiter) {
    throw "-Delimiter ne peut pas etre vide avec -Operator TOKEN."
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

function Get-CleanName {
    # Garde lettres, chiffres, '.', '_' et '-' ; le reste (espaces, / \ : * ? ...) devient '_'
    param([string] $Text)
    $t = ([string]$Text).Trim() -replace '[^\p{L}\p{N}._-]+', '_'
    $t = $t -replace '_{2,}', '_' -replace '-{2,}', '-'
    return $t.Trim('_', '-', '.')
}

function New-GroupRules {
    # Regles de membership pour un code. Plusieurs regles = OU ; plusieurs conditions dans une regle = ET
    param([string] $Code)
    $conds = switch ($Operator) {
        'TOKEN' {
            # Le code doit etre un element entier de la liste : "AB1" ne matche pas "AB12"
            [pscustomobject]@{ Op = 'EQ';          Val = $Code }
            [pscustomobject]@{ Op = 'STARTS_WITH'; Val = "$Code$Delimiter" }
            [pscustomobject]@{ Op = 'ENDS_WITH';   Val = "$Delimiter$Code" }
            [pscustomobject]@{ Op = 'CONTAINS';    Val = "$Delimiter$Code$Delimiter" }
        }
        'REGEX' {
            # Ancre complete : fonctionne que le moteur fasse un "matches" ou un "find"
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
    # Representation texte stable d'un jeu de regles, pour comparer l'existant et le calcule
    param($Rules)
    $sigs = foreach ($r in @($Rules)) {
        if ($null -eq $r) { continue }
        $rk = $r.resourceKindKey
        $conds = @(foreach ($p in @($r.propertyConditionRules)) {
            if ($null -ne $p) { '{0}|{1}|{2}' -f $p.key, $p.compareOperator, $p.stringValue }
        }) | Sort-Object -CaseSensitive
        # Toute autre condition (stat, nom, relation, tag) rend la regle differente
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

    # Normalisation des codes : decoupe sur -Separator, trim, suppression des vides et doublons
    $Values = @($Values | ForEach-Object { [string]$_ -split $Separator } |
        ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique -CaseSensitive)
    if (-not $Values) { Write-Warning "Aucune valeur a traiter."; return }

    # CONTAINS est une recherche de sous-chaine : le code "AB1" matche aussi "AB12".
    if ($Operator -eq 'CONTAINS') {
        foreach ($a in $Values) {
            $over = @($Values | Where-Object { $_ -ne $a -and $_ -like "*$a*" })
            if ($over.Count) {
                Write-Warning "Le groupe du code '$a' contiendra aussi les VMs des codes : $($over -join ', ') (utilise -Operator TOKEN)"
            }
        }
    }
    Write-Host "Regle : $Operator"

    $seenNames = @{}   # insensible a la casse : detecte les collisions apres nettoyage
    $stats = [ordered]@{ crees = 0; maj = 0; inchanges = 0; ignores = 0 }

    foreach ($v in $Values) {
        $name = @(@($Prefix, $Attribute, $v) | ForEach-Object { Get-CleanName $_ } | Where-Object { $_ }) -join '-'
        if ($seenNames.ContainsKey($name)) {
            Write-Warning "Code '$v' ignore : nom '$name' deja utilise par le code '$($seenNames[$name])'."
            $stats.ignores++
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
                Write-Host "[skip]  $name existe deja (-UpdateExisting pour mettre a jour la regle)" -ForegroundColor DarkGray
                $stats.ignores++
                continue
            }
            $grp = Invoke-Ops -Method Get -Path "/resources/groups/$($match.identifier)"
            $md  = $grp.membershipDefinition
            if ((Get-RuleSignature $md.rules) -ceq (Get-RuleSignature $rules)) {
                Write-Host "[ok]    $name regle deja a jour" -ForegroundColor DarkGray
                $stats.inchanges++
                continue
            }
            Write-Verbose "Ancienne regle : $(Get-RuleSignature $md.rules)"
            Write-Verbose "Nouvelle regle : $(Get-RuleSignature $rules)"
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
            if ($PSCmdlet.ShouldProcess($name, "Mettre a jour la regle du custom group ($desc)")) {
                Invoke-Ops -Method Put -Path '/resources/groups' -Body $body | Out-Null
                Write-Host "[maj]   $name  id=$($body.id)" -ForegroundColor Yellow
            }
            $stats.maj++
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

        if ($PSCmdlet.ShouldProcess($name, "Creer custom group ($desc)")) {
            $res = Invoke-Ops -Method Post -Path '/resources/groups' -Body $body
            Write-Host "[cree]  $name  id=$($res.id)" -ForegroundColor Green
        }
        $stats.crees++
    }
    $mode = if ($WhatIfPreference) { 'Bilan (simulation -WhatIf)' } else { 'Bilan' }
    Write-Host ("{4} : {0} cree(s), {1} mis a jour, {2} deja a jour, {3} ignore(s)" -f
        $stats.crees, $stats.maj, $stats.inchanges, $stats.ignores, $mode)
}
finally {
    if ($useOpsToken) {
        try { Invoke-Ops -Method Post -Path '/auth/token/release' | Out-Null } catch { }
    }
}

<#
.SYNOPSIS
    Lists all objects on a vSAN datastore with their applied storage policies.
    Includes unmapped/orphaned objects not associated with any inventory item.
    Exports results to CSV.

.DESCRIPTION
    This script:
    - Connects to vCenter (if not already connected)
    - Enumerates all VMs (with hard disks, swap files), templates, VM namespaces
    - Retrieves SPBM policy + compliance status for each object
    - Detects orphaned/unmapped vSAN objects via VsanQueryObjectIdentities
    - Exports a consolidated CSV report

.PARAMETER vCenterServer
    FQDN or IP of the vCenter server.

.PARAMETER ClusterName
    Target vSAN cluster name. If omitted, all vSAN clusters are processed.

.PARAMETER OutputPath
    Path for the output CSV file. Defaults to .\vSAN-ObjectReport-<date>.csv

.EXAMPLE
    .\vSAN-ObjectInventory.ps1 -vCenterServer vcenter.lab.local -ClusterName "vSAN-Cluster-01"

.EXAMPLE
    .\vSAN-ObjectInventory.ps1 -vCenterServer vcenter.lab.local -OutputPath "C:\Reports\vsan-report.csv"

.EXAMPLE
    # Reuse an existing vCenter session, all vSAN clusters
    Connect-VIServer vcenter.lab.local
    .\vSAN-ObjectInventory.ps1

.NOTES
    Author  : Valentin Collin (valentin@vcollin.com)
    Version : 1.0.1
    Changelog:
      1.0.1 (2026-12-15) - Documentation: author, version and changelog added. No code change.
      1.0.0 (2026-12-14) - First version: vSAN objects with SPBM policy and compliance,
                           orphaned / unmapped objects, CSV export.

    Requires PowerCLI (VCF.PowerCLI or VMware.PowerCLI), Windows PowerShell 5.1 or PowerShell 7+.
    Read-only: no vSAN object is changed or deleted.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$vCenterServer,

    [Parameter(Mandatory = $false)]
    [string]$ClusterName,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = ".\vSAN-ObjectReport-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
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

function Get-vSANClusters {
    param([string]$ClusterFilter)
    if ($ClusterFilter) {
        $clusters = Get-Cluster -Name $ClusterFilter -ErrorAction SilentlyContinue
        if (-not $clusters) {
            Write-Log "Cluster '$ClusterFilter' not found." "ERROR"
            exit 1
        }
    } else {
        $clusters = Get-Cluster | Where-Object { $_.VsanEnabled -eq $true }
    }
    if (-not $clusters) {
        Write-Log "No vSAN-enabled clusters found." "WARN"
        exit 0
    }
    return $clusters
}

#endregion

#region --- vCenter Connection ---

if (-not $global:DefaultVIServer -or $global:DefaultVIServer.IsConnected -eq $false) {
    if (-not $vCenterServer) {
        $vCenterServer = Read-Host "Enter vCenter Server FQDN/IP"
    }
    Write-Log "Connecting to vCenter: $vCenterServer"
    try {
        Connect-VIServer -Server $vCenterServer -ErrorAction Stop | Out-Null
        Write-Log "Connected to $vCenterServer" "SUCCESS"
    } catch {
        Write-Log "Failed to connect to vCenter: $_" "ERROR"
        exit 1
    }
} else {
    Write-Log "Already connected to: $($global:DefaultVIServer.Name)" "INFO"
}

#endregion

#region --- Initialization ---

$report = [System.Collections.Generic.List[PSCustomObject]]::new()
$clusters = Get-vSANClusters -ClusterFilter $ClusterName

#endregion

#region --- Process Each Cluster ---

foreach ($cluster in $clusters) {

    Write-Log "Processing cluster: $($cluster.Name)"

    # Get the vSAN datastore for this cluster
    $vsanDatastore = Get-Datastore -RelatedObject $cluster | Where-Object { $_.Type -eq "vsan" }
    if (-not $vsanDatastore) {
        Write-Log "No vSAN datastore found for cluster '$($cluster.Name)'. Skipping." "WARN"
        continue
    }

    Write-Log "vSAN Datastore: $($vsanDatastore.Name) | Capacity: $([math]::Round($vsanDatastore.CapacityGB,2)) GB | Free: $([math]::Round($vsanDatastore.FreeSpaceGB,2)) GB"

    #region --- Inventory-Based Objects (VMs, Templates, Hard Disks, Swap) ---

    Write-Log "Collecting inventory objects..."
    $allVMs = Get-VM -Datastore $vsanDatastore -ErrorAction SilentlyContinue
    $allTemplates = Get-Template -Datastore $vsanDatastore -ErrorAction SilentlyContinue

    foreach ($vm in $allVMs) {

        # --- VM Home namespace object ---
        try {
            $vmConfig = Get-SpbmEntityConfiguration -VM $vm -ErrorAction SilentlyContinue
            $report.Add([PSCustomObject]@{
                Cluster          = $cluster.Name
                DatastoreName    = $vsanDatastore.Name
                ObjectType       = "VM Home"
                ObjectName       = $vm.Name
                ParentVM         = $vm.Name
                UUID             = $vm.PersistentId
                StoragePolicy    = if ($vmConfig.StoragePolicy) { $vmConfig.StoragePolicy.Name } else { "N/A" }
                ComplianceStatus = if ($vmConfig.ComplianceStatus) { $vmConfig.ComplianceStatus } else { "Unknown" }
                CapacityGB       = ""
                PowerState       = $vm.PowerState
                GuestOS          = $vm.Guest.OSFullName
                Orphaned         = $false
                Notes            = "VM Namespace Object"
            })
        } catch {
            Write-Log "Could not get policy for VM Home: $($vm.Name) - $_" "WARN"
        }

        # --- Hard Disks ---
        $hardDisks = Get-HardDisk -VM $vm -ErrorAction SilentlyContinue
        foreach ($disk in $hardDisks) {
            try {
                $diskConfig = Get-SpbmEntityConfiguration -HardDisk $disk -ErrorAction SilentlyContinue
                $report.Add([PSCustomObject]@{
                    Cluster          = $cluster.Name
                    DatastoreName    = $vsanDatastore.Name
                    ObjectType       = "Hard Disk"
                    ObjectName       = "$($vm.Name) - $($disk.Name)"
                    ParentVM         = $vm.Name
                    UUID             = $disk.Id
                    StoragePolicy    = if ($diskConfig.StoragePolicy) { $diskConfig.StoragePolicy.Name } else { "N/A" }
                    ComplianceStatus = if ($diskConfig.ComplianceStatus) { $diskConfig.ComplianceStatus } else { "Unknown" }
                    CapacityGB       = [math]::Round($disk.CapacityGB, 2)
                    PowerState       = $vm.PowerState
                    GuestOS          = $vm.Guest.OSFullName
                    Orphaned         = $false
                    Notes            = "VM Hard Disk | Filename: $($disk.Filename)"
                })
            } catch {
                Write-Log "Could not get policy for disk: $($disk.Name) on $($vm.Name) - $_" "WARN"
            }
        }

        # --- Swap File (if exists on vSAN) ---
        $swapFile = $vm.ExtensionData.Config.SwapPlacement
        if ($swapFile -eq "vmDirectory") {
            $report.Add([PSCustomObject]@{
                Cluster          = $cluster.Name
                DatastoreName    = $vsanDatastore.Name
                ObjectType       = "Swap File"
                ObjectName       = "$($vm.Name).vswp"
                ParentVM         = $vm.Name
                UUID             = ""
                StoragePolicy    = "VM Swap Object Policy"
                ComplianceStatus = "N/A"
                CapacityGB       = [math]::Round($vm.MemoryGB, 2)
                PowerState       = $vm.PowerState
                GuestOS          = $vm.Guest.OSFullName
                Orphaned         = $false
                Notes            = "VM Swap file (active when VM is powered on)"
            })
        }
    }

    # --- Templates ---
    foreach ($template in $allTemplates) {
        try {
            $tplConfig = Get-SpbmEntityConfiguration -VM $template -ErrorAction SilentlyContinue
            $tplDisks = Get-HardDisk -VM $template -ErrorAction SilentlyContinue
            foreach ($tplDisk in $tplDisks) {
                $tplDiskConfig = Get-SpbmEntityConfiguration -HardDisk $tplDisk -ErrorAction SilentlyContinue
                $report.Add([PSCustomObject]@{
                    Cluster          = $cluster.Name
                    DatastoreName    = $vsanDatastore.Name
                    ObjectType       = "Template Disk"
                    ObjectName       = "$($template.Name) - $($tplDisk.Name)"
                    ParentVM         = $template.Name
                    UUID             = $tplDisk.Id
                    StoragePolicy    = if ($tplDiskConfig.StoragePolicy) { $tplDiskConfig.StoragePolicy.Name } else { "N/A" }
                    ComplianceStatus = if ($tplDiskConfig.ComplianceStatus) { $tplDiskConfig.ComplianceStatus } else { "Unknown" }
                    CapacityGB       = [math]::Round($tplDisk.CapacityGB, 2)
                    PowerState       = "Template"
                    GuestOS          = ""
                    Orphaned         = $false
                    Notes            = "VM Template Disk"
                })
            }
        } catch {
            Write-Log "Could not process template: $($template.Name) - $_" "WARN"
        }
    }

    #endregion

    #region --- Orphaned/Unmapped vSAN Objects ---

    Write-Log "Scanning for orphaned/unmapped vSAN objects in cluster: $($cluster.Name)..."

    try {
        $clusterMoRef   = $cluster.ExtensionData.MoRef
        $vmhost         = ($cluster | Get-VMHost | Where-Object { $_.ConnectionState -eq "Connected" } | Select-Object -First 1)

        if (-not $vmhost) {
            Write-Log "No connected ESXi host found in cluster '$($cluster.Name)'. Skipping orphan scan." "WARN"
            continue
        }

        $vsanIntSys         = Get-View $vmhost.ExtensionData.ConfigManager.VsanInternalSystem
        $vsanClusterObjSys  = Get-VsanView -Id "VsanObjectSystem-vsan-cluster-object-system"

        # Query ALL vSAN object identities — filter where no VM association exists (orphaned)
        $allIdentities = ($vsanClusterObjSys.VsanQueryObjectIdentities($clusterMoRef, $null, $null, $true, $true, $false)).Identities
        $orphanedObjects = $allIdentities | Where-Object { $_.Vm -eq $null }

        Write-Log "Found $($orphanedObjects.Count) orphaned/unmapped vSAN objects."

        foreach ($orphan in $orphanedObjects) {
            try {
                $rawJson   = $vsanIntSys.GetVsanObjExtAttrs($orphan.Uuid)
                $attrs     = $rawJson | ConvertFrom-Json
                $uuids     = $attrs | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name

                foreach ($uuid in $uuids) {
                    $obj = $attrs.$uuid

                    # Parse policy string for spbmProfileName if available
                    $policyName = "Unknown"
                    if ($obj.Policy -match '"spbmProfileName"\s+"([^"]+)"') {
                        $policyName = $Matches[1]
                    } elseif ($obj.Policy -match '"hostFailuresToTolerate"\s+i(\d+)') {
                        $ftt = $Matches[1]
                        $policyName = "[No Profile] FTT=$ftt"
                    }

                    $objectSizeGB = if ($obj.'Object size') { [math]::Round(($obj.'Object size' / 1GB), 2) } else { 0 }

                    $report.Add([PSCustomObject]@{
                        Cluster          = $cluster.Name
                        DatastoreName    = $vsanDatastore.Name
                        ObjectType       = if ($obj.'Object type') { $obj.'Object type' } else { "Unknown" }
                        ObjectName       = if ($obj.'User friendly name') { $obj.'User friendly name' } else { $uuid }
                        ParentVM         = "ORPHANED"
                        UUID             = $uuid
                        StoragePolicy    = $policyName
                        ComplianceStatus = "N/A (Orphaned)"
                        CapacityGB       = $objectSizeGB
                        PowerState       = "N/A"
                        GuestOS          = ""
                        Orphaned         = $true
                        Notes            = "Unmapped vSAN object - Object class: $($obj.'Object class') | Path: $($obj.'Object path')"
                    })
                }
            } catch {
                Write-Log "Could not retrieve attributes for orphan UUID $($orphan.Uuid): $_" "WARN"
                $report.Add([PSCustomObject]@{
                    Cluster          = $cluster.Name
                    DatastoreName    = $vsanDatastore.Name
                    ObjectType       = "Unknown"
                    ObjectName       = $orphan.Uuid
                    ParentVM         = "ORPHANED"
                    UUID             = $orphan.Uuid
                    StoragePolicy    = "Unknown"
                    ComplianceStatus = "N/A (Orphaned)"
                    CapacityGB       = 0
                    PowerState       = "N/A"
                    GuestOS          = ""
                    Orphaned         = $true
                    Notes            = "Could not retrieve extended attributes"
                })
            }
        }
    } catch {
        Write-Log "Failed to query vSAN object identities for cluster '$($cluster.Name)': $_" "ERROR"
    }

    #endregion

    Write-Log "Cluster '$($cluster.Name)' completed. Total objects collected so far: $($report.Count)" "SUCCESS"
}

#endregion

#region --- Export to CSV ---

if ($report.Count -eq 0) {
    Write-Log "No objects collected. Nothing to export." "WARN"
} else {
    Write-Log "Exporting $($report.Count) objects to: $OutputPath"
    $report | Export-Csv -Path $OutputPath -NoTypeInformation -Encoding UTF8 -Delimiter ";"

    # Summary
    Write-Log "--- Export Summary ---" "SUCCESS"
    Write-Log "Total objects      : $($report.Count)" "SUCCESS"
    Write-Log "Inventory objects  : $(($report | Where-Object { $_.Orphaned -eq $false }).Count)" "SUCCESS"
    Write-Log "Orphaned objects   : $(($report | Where-Object { $_.Orphaned -eq $true }).Count)" "SUCCESS"
    Write-Log "Non-compliant      : $(($report | Where-Object { $_.ComplianceStatus -eq 'nonCompliant' }).Count)" "SUCCESS"
    Write-Log "Report saved to    : $(Resolve-Path $OutputPath)" "SUCCESS"
}

#endregion

# vSAN-ObjectInventory.ps1

Lists the objects stored on the vSAN datastore of one or all vSAN clusters, with the **SPBM storage policy** and **compliance status** of each one, and flags the **orphaned / unmapped objects** that no longer belong to any VM in the inventory. Everything is exported to a single CSV report.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.0.1 (see [Changelog](#changelog))
- **Status:** original script, added as is. Not yet re-tested on VCF 5.2 or 9.x: see [Known issues](#known-issues).

## What it does

For each vSAN cluster (or only `-ClusterName`):

| # | Step | How |
|---|---|---|
| 1 | Connect to vCenter (or reuse the current connection) | PowerCLI `Connect-VIServer` |
| 2 | Find the cluster's vSAN datastore, show its capacity and free space | `Get-Datastore -RelatedObject` |
| 3 | **VM Home** objects: policy + compliance of each VM | `Get-SpbmEntityConfiguration -VM` |
| 4 | **Hard disks**: policy, compliance, capacity, file name | `Get-SpbmEntityConfiguration -HardDisk` |
| 5 | **Swap files**, when the VM swap placement is the VM directory | VM config (`SwapPlacement`) |
| 6 | **Template disks**: policy, compliance, capacity | `Get-SpbmEntityConfiguration -HardDisk` |
| 7 | **Orphaned objects**: all object identities of the cluster, keeping those with no VM | vSAN API `VsanQueryObjectIdentities` |
| 8 | Details of each orphan (type, name, class, path, size, policy) | `HostVsanInternalSystem.GetVsanObjExtAttrs` on the first connected host |
| 9 | CSV export (`;` delimiter, UTF-8) and summary | `Export-Csv` |

## Requirements

- **PowerCLI**: `Install-Module VCF.PowerCLI` (or `VMware.PowerCLI`), with the Storage module (`Get-VsanView`, `Get-SpbmEntityConfiguration`)
- Windows PowerShell 5.1 or PowerShell 7+
- A vCenter account with read access to the clusters, VMs and storage policies (read-only is enough: the script changes nothing)
- At least one host in the `Connected` state per cluster for the orphan scan

## Usage

```powershell
# One cluster
.\vSAN-ObjectInventory.ps1 -vCenterServer vcenter.example.local -ClusterName "vSAN-Cluster-01"

# All vSAN clusters, custom output file
.\vSAN-ObjectInventory.ps1 -vCenterServer vcenter.example.local -OutputPath "C:\Reports\vsan-report.csv"

# Reuse an existing connection
Connect-VIServer vcenter.example.local
.\vSAN-ObjectInventory.ps1
```

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-vCenterServer` | prompt | vCenter FQDN or IP. Not needed if already connected |
| `-ClusterName` | all vSAN clusters | Cluster to process |
| `-OutputPath` | `.\vSAN-ObjectReport-<date>.csv` | CSV report path |

## Output

One row per object, with these columns:

`Cluster`, `DatastoreName`, `ObjectType`, `ObjectName`, `ParentVM`, `UUID`, `StoragePolicy`, `ComplianceStatus`, `CapacityGB`, `PowerState`, `GuestOS`, `Orphaned`, `Notes`

Orphaned objects have `Orphaned = True` and `ParentVM = ORPHANED`. The summary at the end counts total, inventory, orphaned and non-compliant objects.

## Known issues

To check in a lab before relying on the report:

- **"Orphaned" is broader than real orphans.** Every object without a VM is flagged: CNS / First Class Disks (Kubernetes persistent volumes, very common with VCF Supervisor), vSAN performance service, file service, iSCSI targets, and namespace folders (ISO, content library). Filter on `ObjectType` before deleting anything.
- **Templates are probably skipped.** `Get-HardDisk -VM` and `Get-SpbmEntityConfiguration -VM` do not take a template object, so each template ends in the `Could not process template` warning.
- **Policy of orphans is always `Unknown`.** `GetVsanObjExtAttrs` returns no `Policy` field; the policy is in the `SpbmProfileUuid` of the object identity.
- **`UUID` column is not the vSAN object UUID** for VMs and disks (`PersistentId` and the PowerCLI `Id` are used), so inventory rows cannot be matched with orphan rows.
- **Swap files are listed only when `SwapPlacement = vmDirectory`**; the default value `inherit` is skipped. The policy shown is a fixed label.
- **Disks on other datastores** of a VM that has at least one file on vSAN are listed as if they were on vSAN.
- **VCF 9 / vSAN storage clusters**: a compute cluster that mounts a remote vSAN datastore can return more than one vSAN datastore, which breaks the capacity line and the `DatastoreName` column.

## Notes

- Read-only: the script never deletes or changes an object.
- `HostVsanInternalSystem` is an internal API: its output can change between vSAN versions (OSA / ESA).

## Changelog

| Version | Date | Changes |
|---|---|---|
| 1.0.1 | 2026-12-15 | Documentation: author, version and changelog added. No code change |
| 1.0.0 | 2026-12-14 | First version: vSAN objects with SPBM policy and compliance, orphaned / unmapped objects, CSV export |

# vSAN LLD: quick start

Two scripts, one goal: **a low level design drawing of every vSAN cluster**, built from what vCenter sees. One view per cluster (vSAN lives inside a cluster). Read-only: only Get calls, nothing is changed anywhere.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Targets:** VCF 5.2 (vCenter / ESXi 8.0 U3) and VCF 9.x, vSAN OSA and ESA
- **Whole VCF instance?** Nothing to do here: [Get-VcfNetworkMap.ps1](../VdsNetworkMap/#vcf-network-map-quick-start) runs both scripts for every domain and links the vSAN LLD in its `index.html`. Clusters without vSAN are skipped.

## 1. Prepare (once)

```powershell
Install-Module VCF.PowerCLI -Scope CurrentUser -AllowClobber -SkipPublisherCheck
git clone https://github.com/vcollincom/VMwareByBroadcom_Scripts.git C:\Scripts\VCF
cd C:\Scripts\VCF\vSphere\VsanLld
```

## 2. Run: pick your case

| Case | Command |
|---|---|
| Every vSAN cluster of a vCenter | `.\Get-VsanClusterMap.ps1 -vCenterServer vc01.example.local -OutputFolder C:\Reports -FilePrefix vc01` then `.\New-VsanLldDiagram.ps1 -InputPath C:\Reports\vc01` |
| One cluster | add `-ClusterName wld01-cl01` to `Get-VsanClusterMap.ps1` |
| Large cluster, faster collection | add `-NoPolicyScan` (no storage policy per VM) |
| Whole VCF instance | `..\VdsNetworkMap\Get-VcfNetworkMap.ps1 ...` (see its quick start) |
| VCF 9.1, vSAN only, through VCF Operations | `$token = Read-Host "VCF SSO API token" -AsSecureString` then `..\VdsNetworkMap\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt.example.local -VsanOnly -OutputFolder C:\Reports\vsan` (every domain, one token, no network map, open `C:\Reports\vsan\index.html`) |

Lab with a self-signed certificate: add `-SkipCertificateCheck`. VCF 9.1 with a VCF SSO token: connect first with `Connect-VIServer vc01.example.local -VcfApiToken $token`, then run `Get-VsanClusterMap.ps1` without `-vCenterServer`.

## 3. Open the result

One `<prefix>-<cluster>-vSAN-LLD.html` per cluster (offline, any browser) and the same drawing as `.drawio`.

- **Tabs** at the top: the other clusters of the same run. Run through `Get-VcfNetworkMap.ps1`: two rows of tabs, first **Index** and one tab per domain (management first, then the VI domains in alphabetical order), then the clusters of the chosen domain. The domain tabs are also on `index.html`.
- **Filters**: hosts (*Standard nodes* groups identical hosts as "Standard node xN", *Every host*, or the first N per site), site / fault domain, **capacity view** (policies in use first, then RAID-1, RAID-5, RAID-6; all "stretched + local RAID" on a stretched cluster), unit **TB / TiB**, traffic highlight.
- Zoom with the mouse wheel, drag to move. Hover a host, a disk group or a network block for details.
- Below the drawing: the **checks**, the hosts and disks table, the network per host.

## Common errors

| Message | Fix |
|---|---|
| `Get-VsanView not found` | Install VCF.PowerCLI (step 1) and open a new PowerShell window |
| `No vSAN cluster in the requested scope` | Normal on a platform without vSAN |
| `esxcli vsan storagepool list failed` | ESA disks need esxcli through vCenter (read-only role is enough): check the role, or run with an admin account. OSA is not affected |
| `storage policy scan failed` | The account needs *Profile-driven storage > View*. Or use `-NoPolicyScan` |
| `VsanQuerySpaceUsage failed` / `what-if capacity failed` | Capacity from vCenter left empty; the drawing still shows the estimates |

---

# Get-VsanClusterMap.ps1

Collects the vSAN design of the clusters of a vCenter and writes five CSV files.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.2.0 (see [Changelog](#changelog-get-vsanclustermapps1))
- **Requirements:** PowerCLI (VCF.PowerCLI or VMware.PowerCLI with VMware.VimAutomation.Storage), Windows PowerShell 5.1 or PowerShell 7+. Read-only vCenter account (plus *Profile-driven storage > View* for the policies).

## What it reads

| Data | Source (Get only) |
|---|---|
| ESA / OSA, deduplication, compression, encryption at rest (KMS), data-in-transit encryption, file service, vSAN storage cluster | vSAN management API `VsanClusterGetConfig` |
| Witness, stretched or 2-node, preferred fault domain | `VSANVcGetWitnessHosts` |
| Host vendor, model, serial, ESXi version, fault domain | vSphere API (`Summary.Hardware`, `Config.VsanHostConfig`) |
| OSA disk groups (cache + capacity) | host vSAN configuration (`StorageInfo.DiskMapping`) |
| ESA storage pool disks | `esxcli vsan storagepool list` + disk size from the host SCSI devices |
| VMkernel adapters, services, MTU, active / standby vmnics and speed, CDP / LLDP switch | host network configuration, `QueryNetworkHint` |
| Capacity: total, free, efficiency ratio, what-if per policy in use | `VsanQuerySpaceUsage` |
| Storage policies in use and their rules | `Get-SpbmEntityConfiguration` on the VMs of the vSAN datastore (VM home) |

## Usage

```powershell
# Every vSAN cluster of a vCenter
.\Get-VsanClusterMap.ps1 -vCenterServer vc01.example.local

# One cluster, fixed file names
.\Get-VsanClusterMap.ps1 -vCenterServer vc01.example.local -ClusterName "wld01-cl01" -OutputFolder C:\Reports -FilePrefix wld01

# Existing connection, clusters by wildcard, no policy scan, no esxcli
.\Get-VsanClusterMap.ps1 -ClusterName "robo*" -NoPolicyScan -NoEsxcli
```

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-vCenterServer` | current connection | vCenter FQDN |
| `-Credential` | asked in the console (account, then password) | vCenter account (read-only is enough) |
| `-ClusterName` | every vSAN cluster | Clusters to read (wildcards accepted) |
| `-OutputFolder` | `.` | Folder of the CSV files |
| `-FilePrefix` | `VsanClusterMap-<yyyyMMdd-HHmmss>` | File name prefix |
| `-NoPolicyScan` | off | Skip the storage policies in use |
| `-NoEsxcli` | off | No esxcli call (ESA disks are then not listed) |
| `-SkipCertificateCheck` | off | Accept an untrusted vCenter certificate (this PowerShell session only), lab use |

## Output (";" delimiter, UTF-8)

| File | One row per | Main columns |
|---|---|---|
| `<prefix>-VsanClusters.csv` | vSAN cluster | `Architecture` (ESA / OSA), `Mode` (Standard / Stretched / 2-node / Storage cluster / Compute only), `Hosts`, `Datastore`, `TotalGB`, `FreeGB`, `EfficiencyRatio`, `WarningThresholdGB`, `ErrorThresholdGB`, `CustomThreshold`, `OverallHealth`, `Deduplication`, `Compression`, `Encryption`, `Kms`, `DataInTransitEncryption`, `FileService`, `StorageCluster`, `PreferredFaultDomain`, `WitnessHost`, `RemoteDatastores` (`datastore@server cluster`, remote vSAN datastores mounted by the cluster), `RemoteClients` (clusters that mount its vSAN datastore) |
| `<prefix>-VsanHosts.csv` | host (and witness, `Role` = Witness) | `FaultDomain`, `Vendor`, `Model`, `Serial`, `EsxiVersion`, `EsxiBuild`, `State` |
| `<prefix>-VsanDisks.csv` | vSAN disk | `Tier` (Cache / Capacity / StoragePool), `DiskGroup`, `Device`, `Vendor`, `Model`, `SizeGB` |
| `<prefix>-VsanNetwork.csv` | VMkernel adapter | `Services`, `IP`, `Mtu`, `Switch`, `PortGroup`, `ActiveNics`, `StandbyNics`, `ActiveSpeedMb`, `ActiveNeighbors`, `StandbyNeighbors` |
| `<prefix>-VsanPolicies.csv` | storage policy in use | `Policy`, `VmCount`, `Protection` (e.g. "Stretched, site mirroring + local RAID-5"), `Rules`, `WhatIfTotalGB`, `WhatIfFreeGB` |
| `<prefix>-VsanHealth.csv` | vSAN health test | `Group`, `Test`, `Health` (green / yellow / red), `Description` |

Capacity thresholds: `WarningThresholdGB` and `ErrorThresholdGB` are the values the vSAN UI uses for its capacity alarms (`CapacityHealthThreshold` of `VsanQuerySpaceUsage`, vSAN 7.0 U1+). Defaults, see [Broadcom KB 326889](https://knowledge.broadcom.com/external/article/326889/vsan-health-service-capacity-utilizatio.html): warning 70 %, error 90 %, lowered when the operations / host rebuild reserve is enabled; custom thresholds win. `VsanHealth.csv` comes from the cached vSAN health summary (no new health test is started).

## Assumptions to check

- vSAN storage cluster (vSAN Max) is read from `VsanMaxConfig` (vSAN 8.0 U2+); compute-only clusters mounting a remote vSAN datastore are not drawn yet.
- `esxcli vsan storagepool list` field names may differ between ESXi builds: the device name is read from `Device`, `DeviceName` or `DisplayName`.
- The what-if capacity call (`VsanQuerySpaceUsage` with the policies in use) is not verified on a real vCenter yet: when it fails, the columns stay empty.
- The capacity thresholds and the health summary (`VsanQueryVcClusterHealthSummary`, cached) are not verified on a real vCenter yet: when they fail, a WARN is logged and the columns / file stay empty.

## Changelog (Get-VsanClusterMap.ps1)

| Version | Date | Changes |
|---|---|---|
| 1.2.0 | 2026-12-18 | Remote vSAN datastores (vSAN HCI Mesh / datastore sharing): a compute-only cluster that mounts the vSAN datastore of another cluster is collected (`Mode` = Compute only, hosts and vSAN network, no disk). New `RemoteDatastores` and `RemoteClients` columns. The local vSAN datastore is found by its vSAN UUID |
| 1.1.0 | 2026-12-17 | vSAN capacity warning / error thresholds (as in the vSAN UI) and overall vSAN health in VsanClusters.csv; new VsanHealth.csv with the vSAN health tests |
| 1.0.3 | 2026-12-17 | Fix: "Index operation failed" on a VMkernel adapter whose port group has no active uplink in its teaming |
| 1.0.2 | 2026-12-17 | The vCenter account is asked in the console (Read-Host): the Windows login dialog could open hidden behind other windows |
| 1.0.1 | 2026-12-17 | `-Credential`, or the vCenter account is asked in the console (Connect-VIServer shows no login window on PowerShell 7). `-SkipCertificateCheck` |
| 1.0.0 | 2026-12-17 | First version: vSAN cluster configuration, witness, hosts, disks (ESA storage pool / OSA disk groups), vSAN network, capacity and storage policies in use, CSV export |

---

# New-VsanLldDiagram.ps1

Draws the vSAN LLD of each cluster from the CSV files, offline: one interactive HTML page and one draw.io file per cluster.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.2.1 (see [Changelog](#changelog-new-vsanllddiagramps1))
- **Requirements:** Windows PowerShell 5.1 or PowerShell 7+, no module, no connection.

## What it draws

- **Sites side by side**: stretched cluster = preferred site and secondary site, standard cluster with fault domains = one box per fault domain, otherwise one box. The **witness** is drawn above with a link to each site (stretched and 2-node), with the vmk that carries the witness traffic.
- **Hosts** as rack servers with the **vendor brand** (color band and name: Dell, HPE, Lenovo, Cisco, Fujitsu, Supermicro, Huawei...), model and ESXi version. Identical hosts (same vendor, model, disks and vSAN network) are drawn once as **Standard node xN**.
- **Disks**: ESA storage pool ("21 × 6.99 TB NVMe") or OSA disk groups (cache disk in orange + capacity disks). Up to `-MaxDisksShown` icons, then "+N". A host with a different disk count is flagged in red.
- **vSAN VMkernel adapter** of each host: vmk, active / standby uplinks, speed, MTU.
- **Host network on one row**: each set of uplinks side by side (speed, services, vmk), standby uplinks dashed, and the switches seen through CDP / LLDP below (a 2-node vSAN link with no switch seen is shown as a possible direct connect).
- **Switches**: one readable box per switch (short name, full name in the tooltip), up to 3 per uplink set, then "+ N more switches".
- **Datastore banner**: type, raw capacity, reserve, usable capacity of the chosen view, a **usage bar** (total, used, free, efficiency ratio) with the vSAN **warning** and **error** thresholds marked on it (the bar turns yellow / red past them), features, policies in use.

Capacity views: the policies in use come first (with the vCenter what-if capacity when collected), then RAID-1, RAID-5 and RAID-6 (stretched: site mirroring + local RAID). A view that is not possible says why (RAID-6 needs 6 hosts, 2-node is RAID-1 only...). Estimate: usable = (raw - reserve) × protection factor, reserve = 10 % operations reserve + one host (host rebuild reserve, from 4 hosts; one host per site when stretched). Factors: RAID-1 FTT1 = 1/2, ESA RAID-5 = 4/5 from 6 hosts (2/3 with 3 to 5 hosts), OSA RAID-5 = 3/4, RAID-6 = 2/3, stretched = × 1/2.

**Compute-only cluster** (it mounts the vSAN datastore of another cluster, vSAN HCI Mesh / datastore sharing): own view with its hosts ("No local vSAN disk") and vSAN network, and a **Remote vSAN datastore** banner (teal, dashed white border, "REMOTE DATASTORE" badge, dashed disk area on the hosts) with the server cluster (link to its LLD), its usage bar, thresholds and features. Check: same vSAN MTU as the server cluster. The server cluster view lists the clusters that mount its datastore ("Also mounted by").

Checks: host count, disk count and size per host, server models, ESXi builds, hosts not connected, missing vSAN vmk, vSAN MTU, vSAN bandwidth (ESA 25G+, OSA all-flash 10G+), vSAN on a single uplink, sites balanced, witness found, datastore usage against the vSAN warning / error thresholds (70 % / 90 % when not collected), and every vSAN health test in yellow or red ("vSAN health: <test>"). The overall vSAN health is shown in the subtitle.

## Usage

```powershell
# Every cluster of the reports
.\New-VsanLldDiagram.ps1 -InputPath C:\Reports\vc01

# One cluster, HTML only, 12 disk icons per host
.\New-VsanLldDiagram.ps1 -InputPath C:\Reports\vc01 -ClusterName "wld01-cl01" -Format Html -MaxDisksShown 12

# Newest set of reports in a folder, diagrams elsewhere
.\New-VsanLldDiagram.ps1 -InputPath C:\Reports -OutputFolder C:\Reports\vsan
```

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-InputPath` | `.` | Prefix of the CSV files, or a folder (newest `*-VsanClusters.csv`) |
| `-ClusterName` | every cluster | Clusters to draw (wildcards accepted) |
| `-MaxDisksShown` | 8 | Disk icons per host before "+N" |
| `-Format` | `Html`, `DrawIo` | Output formats |
| `-OutputFolder` | folder of the input | Output folder |
| `-PassThru` | off | Return one object per cluster (used by Get-VcfNetworkMap.ps1) |

The draw.io file holds the default view (standard nodes, every site, first capacity view, TB). In draw.io, *File > Export as > VSDX* gives a Visio file.

## Changelog (New-VsanLldDiagram.ps1)

| Version | Date | Changes |
|---|---|---|
| 1.2.1 | 2026-12-18 | Remote vSAN datastore clearly marked (teal banner, dashed border, "REMOTE DATASTORE" badge, dashed disk area). Two levels of tabs with Get-VcfNetworkMap 1.5.1: domains, then clusters |
| 1.2.0 | 2026-12-18 | Compute-only clusters that mount a remote vSAN datastore (view, banner, MTU check) and "Also mounted by" on the server cluster. Tabs sorted by name, regrouped by Get-VcfNetworkMap 1.5.0 (Index, management, VI domains) |
| 1.1.0 | 2026-12-17 | Readable switches (one box per switch, short name). Datastore usage as a bar with total, used and free, and the vSAN warning / error thresholds. vSAN health warnings in the checks. Fix: usage percentage shown as 0 % in draw.io |
| 1.0.1 | 2026-12-17 | Fix: "No cluster to draw" on Windows PowerShell 5.1 when the reports hold one vSAN cluster |
| 1.0.0 | 2026-12-17 | First version: one view per cluster (HTML + draw.io), sites / fault domains side by side with the witness above, vendor branded hosts, standard node grouping, ESA storage pool / OSA disk groups, host network on one row, datastore banner with capacity views per RAID and policies in use, TB / TiB, filters, checks |

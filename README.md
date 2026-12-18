# VMwareByBroadcom_Scripts

Automation scripts for the VMware by Broadcom ecosystem (VCF, VCF Operations, vCenter, NSX...).

## Layout

One folder per product, then one sub-folder per script with its own README.

| Product | Script | Description |
|---|---|---|
| VCF Operations | [CustomGroups/New-VcfOpsCustomGroups.ps1](VCF-Operations/CustomGroups/) | Creates dynamic custom groups from a vCenter custom attribute (multi-code values, standard or aggregated VMs) |
| ESXi | [VcfCommissioningPrep/Set-EsxiBaseline.ps1](ESXi/VcfCommissioningPrep/) | Prepares standalone ESXi hosts for VCF commissioning: NTP, DNS/FQDN, single uplink, certificate regenerated with CN = FQDN (VCF 5.2 / ESXi 8.0 U3 and VCF 9.x) |
| vSAN | [ObjectInventory/vSAN-ObjectInventory.ps1](vSAN/ObjectInventory/) | Lists vSAN objects with their storage policy and compliance, and flags orphaned objects no longer in the inventory (CSV report) |
| VCF | [StretchClusterSpec/New-VcfStretchClusterSpec.ps1](VCF/StretchClusterSpec/) | Interactive generator of the JSON spec to stretch a vSAN cluster (management or workload domain, with or without NSX overlay) for the SDDC Manager API (VCF 9.x) |
| vSphere | [VdsNetworkMap/Get-VdsNetworkMap.ps1](vSphere/VdsNetworkMap/) | Maps VDS, uplinks, vmnics, port groups / VLANs and VMkernel adapters of every host (vCenter, cluster or host scope), with the physical switch ports seen through CDP / LLDP (CSV report) |
| VCF | [VdsNetworkMap/Get-VcfNetworkMap.ps1](vSphere/VdsNetworkMap/#vcf-network-map-quick-start) | **Start here** ([quick start](vSphere/VdsNetworkMap/#vcf-network-map-quick-start)). Network map of a whole VCF instance: domains and vCenters from SDDC Manager or VCF Operations, network collection of every vCenter, LLD of every cluster, global and per domain overview, vSAN LLD of every vSAN cluster, index page with tabs per domain and cluster (VCF 5.2 / 9.x; VCF 9.1 single sign-on with a VCF SSO API token) |
| VCF | [VdsNetworkMap/New-VcfNetworkOverview.ps1](vSphere/VdsNetworkMap/#network-overview-new-vcfnetworkoverviewps1) | Network overview of a whole VCF instance or of one workload domain from the VdsNetworkMap CSV files: domains, clusters, switches per site, aggregated links, VMkernel networks, cross-domain checks (interactive HTML + draw.io) |
| vSAN | [VsanLld/Get-VsanClusterMap.ps1](vSphere/VsanLld/) | Collects the vSAN design of every vSAN cluster of a vCenter (Get only): ESA / OSA, standard / stretched / 2-node, witness, fault domains, features, disks (storage pool / disk groups), vSAN network, capacity and vSAN UI thresholds, vSAN health, policies in use, compute-only clusters on a remote vSAN datastore (CSV report) |
| vSAN | [VsanLld/New-VsanLldDiagram.ps1](vSphere/VsanLld/) | Draws the vSAN LLD of each cluster offline: sites and witness, vendor branded hosts, disks, network on one row, datastore banner with capacity per RAID and usage bar with the vSAN thresholds, remote datastores marked, filters, checks (interactive HTML + draw.io). [Quick start](vSphere/VsanLld/#vsan-lld-quick-start). Run for every domain by Get-VcfNetworkMap.ps1 (`-VsanOnly` for the vSAN LLD alone, e.g. through VCF Operations) |
| vSphere | [VdsNetworkMap/New-VdsLldDiagram.ps1](vSphere/VdsNetworkMap/#network-lld-diagram-new-vdsllddiagramps1) | Draws the network LLD of a cluster from the VdsNetworkMap CSV files: hosts, vmnics, neighbor switches and ports, VMkernel adapters, traffic colors, link speed, active / standby paths, sites (interactive HTML + draw.io) |

## Conventions

Author of all scripts: Valentin Collin (valentin@vcollin.com).

- Documentation (comment-based help and README) is in English only. Each script states its author, version and changelog (`.NOTES` and README) and gives usage examples (`.EXAMPLE` and README *Usage*).
- PowerShell scripts run on Windows PowerShell 5.1 and PowerShell 7+, saved as UTF-8 with BOM.
- No passwords, tokens, `*.clixml` files, client names or FQDNs in this repository (see `.gitignore`).
- Always run with `-WhatIf` before a real execution.

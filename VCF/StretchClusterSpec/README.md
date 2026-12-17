# New-VcfStretchClusterSpec.ps1

Interactive generator of the JSON spec used to **stretch a vSAN cluster** across two availability zones in **VMware Cloud Foundation 9.x**, for a management domain or a workload domain cluster.

The engineer runs it on the management workstation, answers the questions (in English), and gets a `ClusterUpdateSpec` JSON file to send to the SDDC Manager API from **VCF Operations** (API Explorer). VCF 9.x only: VCF 5.x has no TEP-less clusters and no `overlayVtepSpec`.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.3.0 (see [Changelog](#changelog))
- **Status:** first version. The JSON was checked against the VCF 9.0 API reference, but it has not yet been sent to a real SDDC Manager: see [Assumptions to check](#assumptions-to-check).

## What it does

- Asks the questions in 7 steps and **validates every answer**: IPv4, CIDR (network address, /8 to /30), FQDN, VLAN ID (0-4094), host ID (UUID), uniqueness of host IDs / FQDNs / vmnics, TEP ranges not overlapping and not containing the gateway. The script does **not** check that the gateway, the TEP ranges and the witness IP are inside their subnet: check this yourself before sending the JSON.
- Warns when AZ1 and AZ2 do not have the same number of hosts, or when the TEP pool is too small (`hosts x active uplinks`).
- Shows a summary and the JSON, then writes the file (UTF-8 without BOM).
- **Does not connect** to VCF Operations, SDDC Manager, vCenter or NSX: every value is typed by hand. Nothing is changed on the platform.

| Step | Questions | JSON fields |
|---|---|---|
| 1. Domain and cluster | Management or workload domain, cluster name, number of AZ1 hosts | (checks only) |
| 2. Networking model | NSX overlay yes/no, NSX Edge cluster on the cluster | `isEdgeClusterConfiguredForMultiAZ` |
| 3. vDS and uplinks | Number of vDS, then for each vDS: name, number of uplinks (1-8), uplink name and vmnic of each uplink (same mapping on every AZ2 host) | `hostSpecs[].hostNetworkSpec.vmNics` |
| 4. AZ2 hosts | Host ID and FQDN of each host | `hostSpecs[].id`, `hostName` |
| 5. NSX overlay (only if overlay) | vDS carrying NSX (if several), vDS uplinks used by NSX (if more than 2), network profile, uplink profile, TEP VLAN, vDS -> NSX uplink mapping, teaming, TEP IP pool | `networkSpec`, `hostSpecs[].hostNetworkSpec.networkProfileName` |
| 6. vSAN witness | FQDN, interface carrying vSAN traffic (**management vmk0** or **dedicated vSAN vmk1**), its IP and subnet, witness traffic shared or not | `witnessSpec`, `witnessTrafficSharedWithVsanTraffic` |
| 7. Options | Deploy without license keys (default yes in VCF 9) | `deployWithoutLicenseKeys` |

### vDS and uplink layouts

| Layout | What the script does |
|---|---|
| 1 vDS, 2 uplinks | NSX uses both uplinks. Teaming choice: load balance (both active) or failover (active / standby) |
| 1 vDS, 4 uplinks (or more) | Asks which vDS uplinks NSX uses (e.g. `uplink3,uplink4`, the others carry VLAN traffic only) |
| 2 vDS or more | Asks which vDS carries the NSX overlay. The vmnics of every vDS go in `vmNics` |
| NSX vDS with 1 uplink | Warns about no NIC redundancy and sets `FAILOVER_ORDER` with that single uplink active |

Checks: each vmnic used once across all vDS, uplink names unique per vDS, NSX uplinks unique, an uplink cannot be both active and standby, and failover keeps at least one standby uplink. NSX uplinks left out of the teaming are reported.

### With or without NSX overlay

- **With overlay**: the JSON contains a `networkSpec` with an AZ2 network profile (`isDefault: false`), an uplink profile (transport VLAN + teaming) and a static TEP IP pool. Each AZ2 host gets `networkProfileName`.
- **Without overlay** (TEP-less cluster): no `networkProfileName` on the hosts, only the `vmNics` mapping, and a `networkSpec` that only says the AZ2 hosts get no TEP IP:

  ```json
  "networkSpec": {
    "nsxClusterSpec": {
      "overlayVtepSpec": { "vtepType": "NO_IP" }
    }
  }
  ```

  Without this block, the validation fails with `Cannot Stretch Tep Less Cluster With TEP Config`.

### Witness: management or vSAN interface

The witness appliance has a management interface (vmk0) and a dedicated vSAN / witness interface (vmk1). The script asks which one carries the vSAN traffic and puts **that interface's IP and subnet** in `witnessSpec.vsanIp` / `witnessSpec.vsanCidr`.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+. No module needed (no PowerCLI cmdlet is called).
- Prerequisites on the platform (VCF 9.0 docs): a network pool for AZ2, AZ2 hosts commissioned (same count as AZ1), vSAN witness deployed and configured, and for a workload domain the management domain default cluster already stretched.
- Stretching is **not supported** with vSphere Supervisor enabled, DPU-backed hosts, vSAN storage policies shared with other clusters, or different L3 subnets between the AZs.

## Usage

```powershell
# Interactive, writes .\stretch-<cluster>-<date>.json
.\New-VcfStretchClusterSpec.ps1

# Choose the output file
.\New-VcfStretchClusterSpec.ps1 -OutputPath C:\VCF\stretch-wld01-cl01.json

# Ask everything and show the JSON, but write no file
.\New-VcfStretchClusterSpec.ps1 -WhatIf
```

Before you start, get the AZ2 host IDs in the VCF Operations API Explorer: `GET /v1/hosts?status=UNASSIGNED_USEABLE` (field `id`).

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-OutputPath` | `.\stretch-<cluster>-<date>.json` | JSON file to write |
| `-WhatIf` | | Shows the JSON without writing the file |

## Sending the JSON

In VCF 9.x the SDDC Manager API is used from **VCF Operations**: Developer Center > APIs & SDKs > API Explorer for SDDC Manager, then select the VCF instance that contains the cluster.

1. `GET /v1/clusters`: note the `id` of the cluster.
2. `POST /v1/clusters/{id}/validations` with the JSON as body. The result must be `SUCCEEDED`.
3. `PATCH /v1/clusters/{id}` with the same JSON.
4. Follow the task in VCF Operations > Fleet Management > Tasks.

## Output example (with overlay, shortened)

```json
{
  "clusterStretchSpec": {
    "hostSpecs": [
      {
        "id": "<host id>",
        "hostName": "esx05.example.local",
        "hostNetworkSpec": {
          "networkProfileName": "cl01-az2-np01",
          "vmNics": [
            { "id": "vmnic0", "vdsName": "cl01-vds01", "uplink": "uplink1" },
            { "id": "vmnic1", "vdsName": "cl01-vds01", "uplink": "uplink2" }
          ]
        }
      }
    ],
    "witnessSpec": { "fqdn": "cl01-vsw01.example.local", "vsanIp": "172.17.11.201", "vsanCidr": "172.17.11.0/24" },
    "witnessTrafficSharedWithVsanTraffic": false,
    "isEdgeClusterConfiguredForMultiAZ": false,
    "deployWithoutLicenseKeys": true,
    "networkSpec": {
      "networkProfiles": [ { "name": "cl01-az2-np01", "isDefault": false, "nsxtHostSwitchConfigs": [ "..." ] } ],
      "nsxClusterSpec": { "ipAddressPoolsSpec": [ "..." ], "uplinkProfiles": [ "..." ] }
    }
  }
}
```

## Assumptions to check

To confirm in a lab (a `POST /validations` call is enough, it changes nothing):

- **`witnessTrafficSharedWithVsanTraffic`**: understood as `true` = witness traffic uses the vSAN VMkernel of the data hosts, `false` = witness traffic separated from vSAN (VCF examples use `false`). The API reference only says "whether witness traffic is shared with vSAN traffic".
- **`hostName`** is written as in the API schema (the docs example seems to write `hostname`).
- **NSX on one vDS only**: when the cluster has several vDS, only one carries the NSX host switch.
- **LACP / LAG uplinks** are not handled (KB 441228 shows that case).
- **TEP pool**: static IP pool only (no DHCP), one subnet.
- **Not generated** (optional in the API): `vsanNetworkSpecs`, `azName`, `licenseKey`, `secondaryAzOverlayVlanId` (deprecated: the TEP VLAN goes in the uplink profile).
- vSAN storage clusters and vSAN compute clusters have their own procedures and are not covered.

## Sources

- [ClusterStretchSpec - SDDC Manager API 9.0](https://developer.broadcom.com/xapis/sddc-manager-api/9.0/data-structures/ClusterStretchSpec/)
- [Update Cluster (PATCH /v1/clusters/{id}) - SDDC Manager API 9.0](https://developer.broadcom.com/xapis/sddc-manager-api/9.0/v1/clusters/id/patch/)
- [Validate Cluster Update Spec (POST /v1/clusters/{id}/validations) - SDDC Manager API 9.0](https://developer.broadcom.com/xapis/sddc-manager-api/9.0/v1/clusters/id/validations/post/)
- [Stretch a Cluster - VCF 9.1](https://techdocs.broadcom.com/us/en/vmware-cis/vcf/vcf-9-0-and-later/9-1/building-your-private-cloud-infrastructure/stretching-clusters/stretch-a-cluster.html)
- [Stretch a vSAN ESA or OSA Cluster Using the SDDC Manager API - VCF 9.0](https://techdocs.broadcom.com/us/en/vmware-cis/vcf/vcf-9-0-and-later/9-0/building-your-private-cloud-infrastructure/stretching-clusters/stretch-a-cluster.html)
- [KB 441228 - Stretching a vSAN cluster across two AZs with LACP (VCF 9.1)](https://knowledge.broadcom.com/external/article/441228/stretching-a-vsan-cluster-across-two-ava.html)

## Changelog

| Version | Date | Changes |
|---|---|---|
| 1.3.0 | 2026-12-17 | Without overlay (TEP-less cluster), the JSON now has `networkSpec.nsxClusterSpec.overlayVtepSpec.vtepType = NO_IP` (fixes `Cannot Stretch Tep Less Cluster With TEP Config`, checked on a customer platform). Next steps point to the API Explorer in VCF Operations |
| 1.2.0 | 2026-12-17 | Removed `Test-IpInCidr` and the "IP inside the subnet" checks on the TEP gateway, TEP IP ranges and witness IP (the function was not found on some customer workstations). These IPs are still checked as IPv4 |
| 1.1.1 | 2026-12-15 | Documentation: author, version and changelog added. No code change |
| 1.1.0 | 2026-12-14 | Asks the number of vDS and uplinks per vDS; NSX uplink subsets and single-uplink teaming handled |
| 1.0.0 | 2026-12-14 | First version: interactive `clusterStretchSpec` JSON generator (management / workload domain, with or without NSX overlay) |

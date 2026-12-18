# VCF network map: quick start

Four scripts, one goal: **a network diagram of every cluster of a VCF instance** (or of a vCenter), built from what vCenter sees (vmnics, VDS, VMkernel adapters, CDP / LLDP neighbors). Read-only: nothing is changed anywhere.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **In most cases you only run one script: `Get-VcfNetworkMap.ps1`.** It runs the three others for you, and the vSAN LLD of every vSAN cluster ([../VsanLld](../VsanLld/)) when the vSAN scripts are there (keep the repository folders as they are).

## 1. Prepare (once)

```powershell
# PowerCLI (VCF.PowerCLI 9.1+ is needed for the VCF 9.1 token)
Install-Module VCF.PowerCLI -Scope CurrentUser -AllowClobber -SkipPublisherCheck

# Get the scripts (keep the folders: the vSAN LLD scripts are read from ..\VsanLld)
git clone https://github.com/vcollincom/VMwareByBroadcom_Scripts.git C:\Scripts\VCF
cd C:\Scripts\VCF\vSphere\VdsNetworkMap
Get-ChildItem *.ps1 | Unblock-File   # only if the files were downloaded as a zip
```

## 2. Run: pick your VCF version

First check your version (VCF Operations or SDDC Manager *About*, or vCenter version: 8.0 U3 = VCF 5.2, 9.0.x = VCF 9.0, 9.1.x = VCF 9.1).

| | VCF 5.2 | VCF 9.0 | VCF 9.1 |
|---|---|---|---|
| Domain list from | SDDC Manager | SDDC Manager | **VCF Operations** (recommended) or SDDC Manager |
| Login | Account + password | Account + password | **One API token** (VCF single sign-on), or account + password |
| PowerCLI | VMware.PowerCLI 13.x or VCF.PowerCLI | VCF.PowerCLI 9.x | **VCF.PowerCLI 9.1+** for the token |
| Command | Case A | Case A | **Case B** (or case A) |

### Case A: VCF 5.2 and VCF 9.0 (SDDC Manager + account)

```powershell
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local
```

The script asks for the SDDC Manager account (e.g. `administrator@vsphere.local`), and uses it for the vCenters too. A workload domain with its own SSO: the script asks for another account for its vCenter. Read-only vCenter account: add `-VCenterCredential (Get-Credential)`.

### Case B: VCF 9.1 (VCF Operations + API token, no password)

VCF 9.1 adds VCF single sign-on (VMware Identity Broker). It covers VCF Operations and the vCenters, **not SDDC Manager**: that is why the domain list is read from VCF Operations.

1. Create the token (once, valid 30 to 180 days): in VCF Operations, *Fleet Management > Identity & Access > API Access > API Clients*, create a client with a role that can read the inventory, then *Generate API Token* and copy it (shown once).
2. Note the **Identity Broker FQDN**, shown on the same page (embedded mode: usually the management vCenter).
3. Run:

```powershell
$token = Read-Host "VCF SSO API token" -AsSecureString
.\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt.example.local
```

No token yet on VCF 9.1? Case A still works.

### Case C: vSphere without VCF, or only some vCenters (any version)

```powershell
.\Get-VcfNetworkMap.ps1 -VCenterServer vc01.example.local, vc02.example.local
```

On VCF 9.1, add `-VcfApiToken $token` to log in with the token instead of an account.

In a lab with self-signed certificates, add `-SkipCertificateCheck` to any case. Only the vSAN LLD: add `-VsanOnly` to any case (see [VsanLld](../VsanLld/)); no vSAN LLD: add `-NoVsan`.

## 3. Open the result

Everything goes to `.\VcfNetworkMap-<date>-<time>\`. Open **`index.html`** in a browser (works offline). Every page has the same **tabs**: first row *Index*, *Overview* and one tab per domain (the management domain first, then the VI domains in alphabetical order); second row the domain overview, the clusters of the domain and its *vSAN LLD*. The index links

- the **global overview** (every domain, cluster, switch and link) and one overview per domain,
- the **LLD of each cluster** (hosts, vmnics, cables, VMkernel adapters, checks). Zoom with the mouse wheel, drag to move, pick the hosts to show in the *Hosts* bar,
- the **vSAN LLD of each vSAN cluster** (sites, witness, hosts, disks, vSAN network, capacity per RAID), see [VsanLld](../VsanLld/). Skip it with `-NoVsan`,
- the `.drawio` files (edit in draw.io, export to Visio / PDF / PNG) and the CSV files.

## Common errors

| Message | Fix |
|---|---|
| `The term '\Get-VcfNetworkMap.ps1' is not recognized` | Start with `.\` (dot backslash) and run it from the script folder |
| `This PowerCLI has no VCF SSO support` | The token needs VCF 9.1 and VCF.PowerCLI 9.1+: install it (step 1) and open a new PowerShell window, or use case A |
| `Authenticode issuer ... is not matching` during `Install-Module` | Add `-SkipPublisherCheck` (old modules signed by VMware, new ones by Broadcom) |
| `... cannot be loaded ... not digitally signed` | `Unblock-File` on the scripts, or `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| SDDC Manager refuses the token | Normal: SDDC Manager is not part of VCF SSO. On VCF 9.1 use case B (`-VcfOperations`) |
| A vCenter login fails | The script asks for another account for that vCenter (or skips it with `-NoPrompt`) |
| Empty or wrong domain list with `-VcfOperations` | Send the JSON files of `<output>\ops-discovery\` to the author |

## Re-draw without collecting again

```powershell
.\New-VcfNetworkOverview.ps1 -InputPath .\VcfNetworkMap-20261216-112751     # overviews
.\New-VdsLldDiagram.ps1 -InputPath .\VcfNetworkMap-20261216-112751\eunl1-w01  # LLD of one domain folder
```

The sections below describe each script in detail.

---

# Get-VdsNetworkMap.ps1

Maps the host networking of the ESXi hosts managed by a vCenter: **vSphere Distributed Switches, uplinks, vmnics, port groups / VLANs and VMkernel adapters**, plus the **physical switch and port in front of each vmnic** as seen through **CDP or LLDP**. Everything is exported to CSV.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.2.0 (see [Changelog](#changelog))
- **Companion script:** [New-VdsLldDiagram.ps1](#network-lld-diagram-new-vdsllddiagramps1) draws the network LLD of a cluster (HTML + draw.io) from these CSV files
- **Targets:** VCF 5.2 (vCenter / ESXi 8.0 U3) and VCF 9.x (vCenter / ESXi 9.x)
- **Status:** 1.0.0 run on a CDP-only VCF environment; 1.0.1 and 1.0.2 fix the issues found there. LLDP output not yet checked on a real switch: see [Assumptions to check](#assumptions-to-check).

## What it does

Scope: the whole vCenter (default), one or more clusters (`-ClusterName`) or one or more hosts (`-VMHostName`).

| # | Step | How |
|---|---|---|
| 1 | Connect to vCenter (or reuse the current connection) | PowerCLI `Connect-VIServer` |
| 2 | Read every VDS and distributed port group once | `Get-View -ViewType VmwareDistributedVirtualSwitch / DistributedVirtualPortgroup` |
| 3 | For each host (Connected or Maintenance): read the network config | `HostSystem.Config.Network` |
| 4 | Map each vmnic to its VDS + uplink name (`uplink1`...), its Standard vSwitch, or `Unused` | `ProxySwitch.Spec.Backing.PnicSpec` + `ProxySwitch.UplinkPort` |
| 4b | Read the vSAN fault domain of the host (sites of a stretched cluster) | `Config.VsanHostConfig.FaultDomainInfo` |
| 5 | Get the CDP / LLDP neighbor of each vmnic | `HostNetworkSystem.QueryNetworkHint` (`PhysicalNicCdpInfo`, `LinkLayerDiscoveryProtocolInfo`) |
| 6 | List the VMkernel adapters with switch, port group, VLAN, IP, gateway, MTU, TCP/IP stack and services | `Config.Network.Vnic` + `Config.VirtualNicManagerInfo` |
| 7 | List the distributed port groups of the VDS used by the hosts in scope | VLAN / trunk / PVLAN / NSX segment, teaming, active and standby uplinks |
| 8 | Export 3 CSV files (`;` delimiter, UTF-8), show a host / vmnic / neighbor table and a summary | `Export-Csv` |

The script is **read-only**: nothing is changed on vCenter, the hosts or the switches.

## Requirements

- **PowerCLI**: `Install-Module VCF.PowerCLI` (or `VMware.PowerCLI`)
- Windows PowerShell 5.1 or PowerShell 7+
- A vCenter account with read access (read-only role is enough)
- To get neighbors:
  - VDS: discovery protocol set to **CDP or LLDP** with operation **Listen** or **Both** (VDS settings > Discovery protocol). A VDS uses only one of the two protocols at a time.
  - Standard vSwitch: CDP only (`esxcli network vswitch standard set -c listen|both`).
  - The physical switch must send CDP or LLDP on the port.

## Usage

```powershell
# Whole vCenter
.\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local

# One cluster
.\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01"

# Several clusters, with a wildcard
.\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "mgmt*", "wld01-cl01"

# One host, reusing an existing connection, custom output folder
Connect-VIServer vcenter.example.local
.\Get-VdsNetworkMap.ps1 -VMHostName "esx01.example.local" -OutputFolder C:\Reports

# Fixed file names (e.g. for a scheduled task)
.\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -OutputFolder C:\Reports -FilePrefix "wld01-network"
```

`-ClusterName` and `-VMHostName` cannot be used together.

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-vCenterServer` | prompt | vCenter FQDN or IP. Not needed if already connected |
| `-ClusterName` | all hosts | Clusters to process (wildcards accepted) |
| `-VMHostName` | all hosts | Hosts to process, as named in vCenter (wildcards accepted) |
| `-OutputFolder` | `.` | Folder for the CSV files, created if missing |
| `-FilePrefix` | `VdsNetworkMap-<yyyyMMdd-HHmmss>` | File name prefix |

## Output

### `<prefix>-Uplinks.csv`: one row per host vmnic

| Columns | Content |
|---|---|
| `Cluster`, `VMHost`, `VsanFaultDomain` (1.1.0+, empty when no fault domain), `HostVendor`, `HostModel`, `EsxiVersion` (1.2.0+, server hardware and ESXi version / build), `Vmnic`, `Mac`, `LinkUp`, `SpeedMb`, `FullDuplex`, `Driver`, `PciSlot` | Physical NIC |
| `SwitchType` (`VDS`, `vSS`, `Unused`), `Switch`, `SwitchVersion`, `SwitchMtu`, `Uplink`, `DiscoveryConfig` | Virtual switch side. `DiscoveryConfig` is `protocol/operation`, e.g. `lldp/both` |
| `NeighborSource`, `NeighborSwitch`, `NeighborPort`, `NeighborMgmtAddress` | Short view: CDP when present, otherwise LLDP |
| `CdpDeviceId`, `CdpPortId`, `CdpPlatform`, `CdpSoftwareVersion`, `CdpMgmtAddress`, `CdpNativeVlan`, `CdpMtu`, `CdpSystemName`, `CdpLocation` | Full CDP data |
| `LldpChassisId`, `LldpPortId`, `LldpSystemName`, `LldpPortDescription`, `LldpMgmtAddress`, `LldpPortVlan`, `LldpSystemDescription`, `LldpRawParameters` | Full LLDP data. `LldpRawParameters` holds every TLV received, as `key=value \| ...` |

### `<prefix>-VMkernel.csv`: one row per host VMkernel adapter

`Cluster`, `VMHost`, `Vmk`, `Services` (e.g. `management`, `vmotion`, `vsan`, `vSphereReplication`...), `TcpIpStack`, `SwitchType`, `Switch`, `PortGroup`, `Vlan`, `Teaming`, `ActiveUplinks`, `StandbyUplinks`, `IPv4`, `SubnetMask`, `Dhcp`, `Gateway`, `Mtu`, `Mac`

`Gateway` is the adapter's own gateway when overridden, otherwise the default gateway of its TCP/IP stack.

### `<prefix>-PortGroups.csv`: one row per distributed port group of the VDS in scope

`Switch`, `PortGroup`, `UplinkPortGroup`, `Backing` (`standard` or `nsx`), `Vlan` (`VLAN 100`, `Trunk 0-4094`, `PVLAN 200`, `None`, `NSX segment`), `Teaming`, `ActiveUplinks`, `StandbyUplinks`, `NsxSegmentId`, `Key`

A report with no rows (for example no VDS in scope) is not written; a warning says so.

At the end, the console shows a `VMHost / Vmnic / Switch / Uplink / NeighborSwitch / NeighborPort` table and a summary, with a warning for vmnics that are up but have no CDP/LLDP neighbor.

## Assumptions to check

To check in a lab before relying on the report:

- **LLDP TLV key names.** ESXi returns LLDP data as key/value pairs; the script looks for `System Name`, `Port Description`, `Management Address`, `System Description` and a few VLAN key spellings. If a column stays empty, the value is still in `LldpRawParameters`: give the key name and the script can be adjusted.
- **NSX TEP VMkernel adapters** (`vmk10`, `vmk11` on the `vxlan` stack) sit on a distributed port with no port group: `PortGroup` shows `(port <key>, no port group)` and `Vlan` / teaming stay empty (the TEP VLAN is set in the NSX uplink profile). `Services` can be empty because NSX does not register them as a vSphere service.
- **Per-port overrides.** The VLAN and teaming shown for a VMkernel adapter come from its port group defaults; a VLAN or teaming override on the individual distributed port is not read.
- **Several vCenters.** The script works on one vCenter: `-vCenterServer`, otherwise the default connection. Run it once per vCenter (management and each workload domain in VCF).
- **IPv6** addresses of VMkernel adapters are not exported.

## Whole VCF instance (Get-VcfNetworkMap.ps1)

Runs both scripts on every workload domain of a VCF instance: asks SDDC Manager which vCenter runs each domain, collects the network configuration of each vCenter with Get-VdsNetworkMap.ps1, draws the LLD of each cluster with New-VdsLldDiagram.ps1, draws the network overview of the whole instance and of each workload domain with New-VcfNetworkOverview.ps1, and writes an `index.html` that links everything. With `-VCenterServer` instead of `-SddcManager`, it does the same on the given vCenters, without SDDC Manager. To work on one vCenter by hand, the two scripts below still run on their own.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.6.0 (see [Changelog](#changelog-get-vcfnetworkmapps1))
- **Targets:** VCF 5.2 (SDDC Manager 5.2, vCenter 8.0 U3) and VCF 9.x
- **Requirements:** PowerCLI (VCF.PowerCLI 9.1+ for VCF SSO), Windows PowerShell 5.1 or PowerShell 7+, Get-VdsNetworkMap.ps1 1.1.0+, New-VdsLldDiagram.ps1 1.0.2+ and New-VcfNetworkOverview.ps1 in the same folder. Read-only.

| # | Step | How |
|---|---|---|
| 0 | VCF SSO (optional, VCF 9.1+) | `-VcfApiToken`: the API token is exchanged once at VCF Identity Broker for a bearer token, used for VCF Operations and every vCenter (see [VCF single sign-on](#vcf-single-sign-on-vcf-91)) |
| 1 | Domains and vCenters | `-SddcManager` (VCF 5.2 / 9.x): SDDC Manager API `POST /v1/tokens`, `GET /v1/domains`, `GET /v1/vcenters`. Or `-VcfOperations` (VCF 9.1, VCF SSO): VCF Operations API `GET /suite-api/api/adapters`, `GET /suite-api/api/integrations/vcf/<id>/domains` (raw answers kept in `ops-discovery\`); without a readable VCF integration, one entry per vCenter adapter |
| 2 | Connect to the vCenter of each domain | `Connect-VIServer` with VCF SSO (`-VcfApiToken`), or with `-VCenterCredential` (default: the SDDC Manager credential). On a failed login (isolated SSO domain), asks for another credential once, unless `-NoPrompt` |
| 3 | Collect | `Get-VdsNetworkMap.ps1` on the whole vCenter -> `<OutputFolder>\<domain>\<domain>-*.csv` |
| 4 | Draw | `New-VdsLldDiagram.ps1` -> one HTML + one draw.io per cluster, in the same folder |
| 4b | vSAN (1.3.0+) | `..\VsanLld\Get-VsanClusterMap.ps1` + `New-VsanLldDiagram.ps1` -> `<domain>-vsan-*.csv` and one vSAN LLD (HTML + draw.io) per vSAN cluster. Domains without vSAN show "no vSAN cluster". Off with `-NoVsan` |
| 5 | Overview | `<OutputFolder>\domains.csv`, then `New-VcfNetworkOverview.ps1` -> `VCF-Network-Overview.html` / `.drawio` (every domain) and `<domain>\<domain>-Network-Overview.html` / `.drawio` |
| 6 | Index and tabs | `<OutputFolder>\index.html`: overviews, domains, vCenters, clusters, warnings of the checks, links to the LLD and CSV files. Every page gets tabs: Index, overview, one tab per domain (management first, then VI in alphabetical order), then the clusters of the domain (network and vSAN) |

### Usage

```powershell
# Every workload domain, credentials prompted for
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local

# Some domains, same account for SDDC Manager and vCenter
$cred = Get-Credential administrator@vsphere.local
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $cred -DomainName "wld*" -OutputFolder C:\Reports\VCF

# Read-only vCenter account, every host drawn, site from the switch names
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $sddc -VCenterCredential $ro -MaxHostsPerSite 0 -SiteRegex '^SW-([^_]+)_'

# vCenter only (no SDDC Manager): same folders, LLD and index
.\Get-VcfNetworkMap.ps1 -VCenterServer vc01.example.local, vc02.example.local -VCenterCredential $ro

# VCF 9.1 single sign-on: domains from VCF Operations, one API token for VCF Operations and every vCenter
$token = Read-Host "VCF SSO API token" -AsSecureString
.\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt-a.example.local

# Same, vSAN LLD only (no network map)
.\Get-VcfNetworkMap.ps1 -VcfOperations ops.example.local -VcfApiToken $token -IdentityBroker vc-mgmt-a.example.local -VsanOnly -OutputFolder C:\Reports\vsan

# SDDC Manager with its own account (not in VCF SSO), vCenters with the token
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $sddc -VcfApiToken $token

# vCenter only mode with VCF SSO: PowerCLI finds the VCF SSO instance of each vCenter
.\Get-VcfNetworkMap.ps1 -VCenterServer vc-mgmt-a.example.local, vc-wld01-a.example.local -VcfApiToken $token

# Scheduled collection: CSV only, never prompts
.\Get-VcfNetworkMap.ps1 -SddcManager sddc-manager.example.local -SddcCredential $cred -NoPrompt -NoDiagram -OutputFolder D:\Reports\VCF
```

### Parameters

| Parameter | Default | Description |
|---|---|---|
| `-SddcManager` | required (or `-VCenterServer`) | SDDC Manager FQDN |
| `-VCenterServer` | | vCenter only mode: one or more vCenter FQDNs, no SDDC Manager |
| `-VcfOperations` | | VCF 9.1+: VCF Operations FQDN, source of the domains and vCenters instead of SDDC Manager |
| `-OpsCredential` | prompt (when no `-VcfApiToken`) | VCF Operations local account |
| `-SddcCredential` | prompt | SDDC Manager account |
| `-VCenterCredential` | SDDC Manager credential (prompt in vCenter only mode) | vCenter account (read-only role is enough) |
| `-VcfApiToken` | | VCF 9.1+ single sign-on: VCF SSO API token (SecureString), used for VCF Operations and every vCenter. A vCenter credential is only asked for a vCenter that refuses it. Not accepted by SDDC Manager |
| `-IdentityBroker` | | FQDN of the VCF Identity Broker. Required with `-VcfApiToken` and `-VcfOperations` |
| `-IdentityBrokerTenant` | `CUSTOMER` | Tenant in the token URL `/acs/t/<tenant>/token` |
| `-DomainName` | all domains | Workload domains to process (wildcards accepted) |
| `-OutputFolder` | `.\VcfNetworkMap-<yyyyMMdd-HHmmss>` | Output folder, created if missing |
| `-SiteMap`, `-SiteRegex`, `-NoSiteAutoDetect`, `-Format` | | Passed to New-VdsLldDiagram.ps1 and New-VcfNetworkOverview.ps1 |
| `-MaxHostsPerSite` | 4 | Passed to New-VdsLldDiagram.ps1 |
| `-NoDiagram` | off | CSV reports only: no LLD, no overview |
| `-NoVsan` | off | No vSAN LLD (also skipped when the VsanLld scripts are not found) |
| `-VsanOnly` | off | vSAN LLD only: no network collection, LLD or overview. Works with every source (`-VcfOperations`, `-SddcManager`, `-VCenterServer`) and login mode |
| `-NoPrompt` | off | Never ask for a credential; a vCenter whose login fails is skipped |
| `-SkipCertificateCheck` | off | Accept untrusted certificates (SDDC Manager API and vCenter), lab use |

### VCF single sign-on (VCF 9.1+)

From VCF 9.1, VMware Identity Broker gives one sign-on (VCF SSO) to the VCF components, **except SDDC Manager and ESX**. With an API token, the script logs in once for VCF Operations (inventory of the domains) and every vCenter:

1. In the VCF console (VCF Operations > Fleet Management > Identity & Access, or the API Access page of a component), create an **API client** with a role that can read the inventory, then **Generate API Token** (valid 30 to 180 days). Keep it in a vault.
2. Run with `-VcfApiToken` (SecureString) and `-IdentityBroker <FQDN>`. The script exchanges the token at `POST https://<IdentityBroker>/acs/t/<tenant>/token` (`grant_type=urn:custom:vcf:params:oauth:grant-type:api-token`) for a bearer token (valid 30 min by default), sends it to the VCF Operations API (`-VcfOperations`), and logs in to each vCenter with `New-VcfOAuthSecurityContext` + `Connect-VIServer -VcfOAuthSecurityContext` (PowerCLI 9.1). Without `-IdentityBroker` (vCenter only mode), it uses `Connect-VIServer -VcfApiToken` and PowerCLI finds the VCF SSO instance.
3. A vCenter that refuses the token (workload domain with its own SSO) falls back to `-VCenterCredential`, or a prompt unless `-NoPrompt`.
4. SDDC Manager refuses the token: on VCF 9.1 use `-VcfOperations`; on VCF 5.2 / 9.0 keep `-SddcManager` with `-SddcCredential` (the token can still be used for the vCenters).

### Changelog (Get-VcfNetworkMap.ps1)

| Version | Date | Changes |
|---|---|---|
| 1.6.0 | 2026-12-18 | Tabs on the network pages (overviews and cluster LLD): Index, global overview, one tab per domain (management first, then VI domains in alphabetical order), then the domain overview, its clusters and its vSAN LLD. Index page: one network row and one vSAN row |
| 1.5.1 | 2026-12-18 | vSAN tabs on two levels: one tab per domain (Index, management, VI domains in alphabetical order), then the clusters of the domain |
| 1.5.0 | 2026-12-18 | vSAN tabs on `index.html` and on every vSAN LLD page: Index, then the management domain, then the VI domains in alphabetical order. Compute-only clusters with a remote vSAN datastore are drawn |
| 1.4.0 | 2026-12-18 | `-VsanOnly`: vSAN LLD only (for example through VCF Operations with one VCF SSO token), no network map |
| 1.3.0 | 2026-12-17 | vSAN LLD per vSAN cluster (Get-VsanClusterMap.ps1 + New-VsanLldDiagram.ps1 from `..\VsanLld`), vSAN links and warnings in `index.html`, `-NoVsan` |
| 1.2.0 | 2026-12-17 | VCF 9.1 single sign-on: `-VcfApiToken`, `-IdentityBroker`, `-IdentityBrokerTenant`. One VCF SSO API token (VMware Identity Broker) for VCF Operations and every vCenter, fallback to the credentials for a vCenter that refuses it. New `-VcfOperations` / `-OpsCredential` inventory source (VCF 9.1); SDDC Manager kept for VCF 5.2 / 9.0 (own credential) |
| 1.1.1 | 2026-12-16 | Signature "Made by valentin@vcollin.com" and copyright in the index footer |
| 1.1.0 | 2026-12-16 | Network overview: global view and one view per workload domain (New-VcfNetworkOverview.ps1), `domains.csv`, links in `index.html` |
| 1.0.0 | 2026-12-16 | First version: SDDC Manager domains / vCenters (or `-VCenterServer` without SDDC Manager), collection per vCenter, LLD per cluster, index page |

## Network overview (New-VcfNetworkOverview.ps1)

Draws the high-level view that the per-cluster LLD does not give: every workload domain and cluster on one page, the neighbor switches grouped by site, and the links between them. Two views:

- **Global**: every domain on one page. In the HTML page, the domain buttons highlight one domain and dim the others.
- **Domain**: one page per workload domain, with only its clusters and switches.

In both HTML pages, zoom with the mouse wheel, a double-click or the **+ / − / Width / Fit / 1:1** buttons, and drag to pan.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.2.0 (see [Changelog](#changelog-new-vcfnetworkoverviewps1))
- **Requirements:** Windows PowerShell 5.1 or PowerShell 7+, no module, no vCenter connection (works offline on the CSV files)
- **Input:** the output folder of Get-VcfNetworkMap.ps1 (one subfolder per domain + `domains.csv` with type and vCenter), or any folder of Get-VdsNetworkMap.ps1 reports (one subfolder, or one file prefix, per domain)

### What it draws

| Element | How |
|---|---|
| Switches | CDP / LLDP neighbors drawn as 1U switches in the vendor color, with vendor and model, used ports lit in the link speed color, grouped in site bands. With two sites, the first site is above the domains and the second one below, so a stretched cluster links up and down |
| Domains | One frame per workload domain with a MGMT / VI badge (vCenter in the tooltip) when `domains.csv` is there |
| Clusters | One card per cluster: one ESXi server icon per site, in the server vendor color with vendor and model, stacked with a "×N" badge for N hosts, its vmnic ports colored by speed; one pill per traffic type (MGMT, vMotion, vSAN, NSX TEP...) with VLAN, subnet and MTU in the tooltip; a red badge with the number of warnings. A click opens the cluster LLD when the file is found |
| Links | One line per cluster and switch, labeled with the number of vmnics and their speed ("16 × 25G", "1 down" in red). Color = speed, width = speed and number of links |
| Checks | VDS cabled to one switch only, same VLAN with two subnets on one switch, MTU differences for one service between clusters, switches shared by domains, VMkernel adapters without service, vmnics without neighbor |
| Tables | VMkernel networks (domain, cluster, service, VDS, port group, VLAN, subnet, MTU, hosts) and switches (site, platform, management address, ports, domains, clusters) |

Vendors: server vendor and model from the `HostVendor` / `HostModel` columns (Get-VdsNetworkMap 1.2.0+; older reports draw a plain ESXi icon), switch vendor and model from CDP (platform, software version) or LLDP (system description). Known vendors: Dell, HPE, Aruba, Lenovo, Cisco, Arista, Juniper, NVIDIA / Mellanox, Huawei, Extreme, Supermicro, Fujitsu, Inspur, Intel, VMware (nested ESXi), SONiC. The colors are approximate brand colors, set in the `$VendorTable` of the script (same table in New-VdsLldDiagram.ps1).

Sites: `-SiteMap`, then `-SiteRegex`, then the switch names (switches cabled together form a group, the site is the first switch name token shared within each group: `SW-NLDW6_1_05_A` and `SW-NLDW6_1_07_A` -> NLDW6). A host takes the site of most of its switches, then its vSAN fault domain.

### Usage

```powershell
# Global view + one view per domain, from a Get-VcfNetworkMap run (Get-VcfNetworkMap 1.1.0+ already does it)
.\New-VcfNetworkOverview.ps1 -InputPath .\VcfNetworkMap-20261216-112751

# Only the view of one domain
.\New-VcfNetworkOverview.ps1 -InputPath .\VcfNetworkMap-20261216-112751 -View Domain -DomainName "*w01*"

# Reports collected by hand (one subfolder per vCenter), sites from the switch names, HTML only
.\New-VcfNetworkOverview.ps1 -InputPath C:\Reports -View Global -SiteRegex '^SW-([^_]+)_' -Format Html
```

### Parameters

| Parameter | Default | Description |
|---|---|---|
| `-InputPath` | current folder | Get-VcfNetworkMap output folder, folder of reports, or one `*-Uplinks.csv` |
| `-DomainName` | all | Domains to draw (wildcards accepted) |
| `-View` | `Global`, `Domain` | Which views to write |
| `-SiteMap`, `-SiteRegex`, `-NoSiteAutoDetect` | | Same as New-VdsLldDiagram.ps1 |
| `-Format` | `Html`, `DrawIo` | Output formats |
| `-OutputFolder` | input folder | Folder of the global view; domain views go to the domain subfolders |
| `-Title` | `VCF network overview` | Title of the global view |
| `-PassThru` | off | Returns one object per view (View, Domain, Html, DrawIo, Warnings) |

Output: `VCF-Network-Overview.html` / `.drawio` (global) and `<domain>-Network-Overview.html` / `.drawio` (per domain).

### Changelog (New-VcfNetworkOverview.ps1)

| Version | Date | Changes |
|---|---|---|
| 1.2.0 | 2026-12-16 | HTML page: zoom (mouse wheel, double-click, + / - / Width / Fit / 1:1 buttons) and pan (drag) |
| 1.1.0 | 2026-12-16 | Vendor: server icons and switches in the vendor color with vendor and model, vendor legend, ESXi hardware table. Signature "Made by valentin@vcollin.com" and copyright on the diagrams |
| 1.0.0 | 2026-12-16 | First version: global and per domain network overview (HTML + draw.io): domains, clusters, switches per site, aggregated links, VMkernel networks, cross-domain checks |

## Network LLD diagram (New-VdsLldDiagram.ps1)

Draws the network low-level design of each cluster from the CSV files above: ESXi hosts, vmnics grouped by VDS / vSS, neighbor switches with their ports, VMkernel adapters with their services, and the cables between them.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.2.2 (see [Changelog](#changelog-new-vdsllddiagramps1))
- **Requirements:** Windows PowerShell 5.1 or PowerShell 7+, no module, no vCenter connection (works offline on CSV files from any environment)

### What it draws

| Element | How |
|---|---|
| Cable color | Traffic carried by the cable: Management, vMotion, vSAN, NSX TEP, Replication, FT, NVMe/TCP, Provisioning, BMC, VMkernel without service. One line per traffic type |
| Cable style | Solid = active uplink, **dashes = passive (standby) uplink** of the traffic, dotted = inferred (NSX TEP and Standard vSwitch: no teaming in the reports) |
| Cable width | Link speed (100M to 100G) |
| VMkernel row | Adapter, service, IP, VLAN, MTU; one dot under each vmnic it uses (filled = active, ring = standby, dotted ring = inferred) |
| Interfaces | vmnic and switch port color = link speed (1G, 10G, 25G, 40/50G, 100G); red border = link down; dashed border = USB NIC (BMC) |
| Physical cards | Badge **C1, C2...** on each vmnic: its physical card, from the PCI address (`PciSlot` column). Ports of one card share `domain:bus:device` and differ by function (`0000:1a:00.0`, `.1`, `.2`...). The host title lists its cards with their driver |
| Large clusters | Above `-MaxHostsPerSite` hosts in a site (default 4), hosts with the same network configuration are drawn once as a stacked **Standard node xN** card; switch port labels show `+N`. Every host and port stays in the **cabling table** of the HTML page |
| Sites | Colored bands. Site of a host: `-SiteMap`, then vSAN fault domain (`VsanFaultDomain` column), then `-SiteRegex` on its switches, then **automatic detection**: hosts and switches cabled together form a site, named after the switch name token that differs between sites (`SW-NLDW6_1_05_A` / `SW-NLDW7_1_05_A` -> NLDW6 / NLDW7). With a fault domain, the detected name is shown next to it. Two sites (stretched cluster): the second site is drawn below the first one, mirrored, switches face to face on each side of a separator line, joined through an inter-site cloud (DCI / WAN, drawn as a reminder only: vCenter does not see it). Three sites or more: side by side, joined by a dotted link |
| Checks | Switch redundancy per VDS, vmnic down, link up without CDP/LLDP neighbor, VMkernel adapter without service, MTU (VMkernel > VDS, VDS > physical port), mixed link speeds on a VDS, **VDS with every uplink on one physical card** (one card failure takes all of them down). Shown in the console and in the HTML page |

### Usage

```powershell
# Latest reports in a folder, one HTML + one draw.io per cluster
.\New-VdsLldDiagram.ps1 -InputPath C:\Reports

# One cluster, site taken from the switch name (SW-NLDW6_1_05_A -> NLDW6)
.\New-VdsLldDiagram.ps1 -InputPath C:\Reports\VdsNetworkMap-20261216-091821-Uplinks.csv -ClusterName "wld01-cl01" -SiteRegex '^SW-([^_]+)_'

# Every host drawn, even on a large cluster
.\New-VdsLldDiagram.ps1 -InputPath C:\Reports -MaxHostsPerSite 0

# Sites from a mapping file, HTML only
.\New-VdsLldDiagram.ps1 -InputPath C:\Reports -SiteMap .\sites.csv -Format Html

# Collect, then draw
.\Get-VdsNetworkMap.ps1 -vCenterServer vcenter.example.local -ClusterName "wld01-cl01" -OutputFolder C:\Reports -FilePrefix wld01
.\New-VdsLldDiagram.ps1 -InputPath C:\Reports\wld01
```

`sites.csv` (`;` or `,` delimiter, wildcards accepted, first match wins; `Name` is a host or a switch):

```text
Name;Site
sw-par-*;Paris
sw-lyo-*;Lyon
esx0[1-4]*;Paris
```

### Parameters

| Parameter | Default | Description |
|---|---|---|
| `-InputPath` | `.` | Folder (latest `*-Uplinks.csv` in it), one of the CSV files, or the file prefix |
| `-ClusterName` | all clusters | Clusters to draw (wildcards accepted) |
| `-SiteMap` | none | CSV file with `Name` and `Site` columns |
| `-SiteRegex` | none | Regex on the neighbor switch name; the first capture group is the site |
| `-NoSiteAutoDetect` | off | Do not detect sites from the cabling and switch names |
| `-MaxHostsPerSite` | `4` | Hosts drawn per site before identical hosts become standard nodes; `0` = draw every host |
| `-Format` | `Html`, `DrawIo` | Output formats |
| `-OutputFolder` | folder of the input files | Output folder, created if missing |
| `-FilePrefix` | prefix of the input files | Output file name prefix |
| `-PassThru` | off | Also return one object per cluster (Cluster, Hosts, Sites, Warnings, Findings, Html, DrawIo) |

### Output

Per cluster:

- `<prefix>-<cluster>-LLD.html`: self-contained page (no internet needed). Zoom with the mouse wheel, a double-click or the **+ / − / Width / Fit / 1:1** buttons (keys `+`, `-`, `0`), drag to pan. The **Hosts** bar picks what is drawn: **Standard nodes** (as in draw.io) or **Every host**, the first N hosts of each site, or hosts ticked one by one in **Choose hosts**; the diagram and the cabling table are redrawn with those hosts only. Click a traffic type to isolate its path, hover any element for its details (IP, port group, active / standby uplinks, switch port...). Checks are listed under the diagram.
- `<prefix>-<cluster>-LLD.drawio`: editable diagram for draw.io / diagrams.net (desktop or web). Export to PNG, SVG, PDF or Visio from there.

**Visio:** open the `.drawio` file in draw.io, then *File > Export as > VSDX*. The shapes stay editable in Visio (boxes, text and lines; the cloud may be converted to a plain shape).

### Limits

- **NSX TEP teaming** is defined in the NSX uplink profile, not in vCenter: TEP paths are drawn as inferred on every uplink of the VDS.
- **Standard vSwitch teaming** is not in the reports: vSS paths are drawn as inferred.
- **Physical cards** are found from the PCI address. A few cards expose their ports behind an internal PCIe switch, on different bus numbers: they would show as two cards. Check against the server inventory if in doubt.
- **Inter-site links** (DCI, ISL) are not discovered: the link drawn between sites only marks where they are.
- **Automatic site detection** sees each separate group of cabled switches as a site. Several racks on separate leaf pairs in one site would show as several sites: use `-SiteMap`, `-SiteRegex` or `-NoSiteAutoDetect`.
- The layout puts every drawn host of a site on one row: large clusters give a wide diagram (zoom, or pick fewer hosts, in the HTML page; zoom in draw.io).

### Changelog (New-VdsLldDiagram.ps1)

| Version | Date | Changes |
|---|---|---|
| 1.2.2 | 2026-12-17 | Passive (standby) uplinks: longer dashes scaled to the line width, readable at any zoom (HTML and draw.io); legend drawn with line samples (active, passive, inferred) |
| 1.2.1 | 2026-12-16 | Cables drawn over the hosts and switches (draw.io and HTML): they no longer pass behind the ESXi frame before reaching the vmnic |
| 1.2.0 | 2026-12-16 | HTML page: zoom (mouse wheel, double-click, + / - / Width / Fit / 1:1 buttons) and pan (drag); host picker: standard nodes or every host, first N hosts per site, or hosts chosen one by one (diagram and cabling table redrawn) |
| 1.1.0 | 2026-12-16 | Vendor: server vendor and model on each host (pill in the vendor color, needs Get-VdsNetworkMap 1.2.0+), switch vendor from CDP / LLDP (switch drawn in the vendor color) |
| 1.0.2 | 2026-12-16 | Signature "Made by valentin@vcollin.com" and copyright on the diagram (HTML and draw.io) and in the page footer |
| 1.0.1 | 2026-12-16 | Fix: error `op_Multiply` (or a wrong layout) on the second cluster when the input holds several clusters, e.g. a workload domain vCenter |
| 1.0.0 | 2026-12-16 | First version: HTML and draw.io LLD from the Get-VdsNetworkMap CSV reports, traffic colors, link speed, active / standby / inferred paths, sites (mapping file, vSAN fault domain, switch name regex, automatic detection), two-site mirrored layout with inter-site cloud, standard nodes above `-MaxHostsPerSite`, interface colors by speed, physical card badges and card redundancy check, cabling table, checks |

## Changelog

| Version | Date | Changes |
|---|---|---|
| 1.2.0 | 2026-12-16 | New `HostVendor`, `HostModel` and `EsxiVersion` columns in the Uplinks report, used by the diagrams to show the server vendor |
| 1.1.0 | 2026-12-16 | New `VsanFaultDomain` column in the Uplinks report (vSAN fault domain of the host), used by New-VdsLldDiagram.ps1 to place hosts per site |
| 1.0.2 | 2026-12-15 | Fix: `Index operation failed` for VMkernel adapters on a distributed port without port group (NSX TEP `vmk10` / `vmk11`); `PortGroup` then shows `(port <key>, no port group)` |
| 1.0.1 | 2026-12-15 | Fix: reading the VDS failed (property path into a VDS subtype), which caused an error and left the PortGroups report empty and the VDS version / discovery columns blank. Fix: `Cluster` column showed `System.String[]`. Empty reports are no longer written |
| 1.0.0 | 2026-12-15 | First version: vmnic / VDS uplink mapping, CDP and LLDP neighbors, VMkernel adapters, distributed port groups, CSV export |

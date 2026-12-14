# Set-EsxiBaseline.ps1

Prepares freshly installed **standalone ESXi hosts** (no vCenter) to be **commissioned in VMware Cloud Foundation (VCF)**.
It applies the minimum host settings the commissioning checks need, and regenerates the self-signed certificate so that its CN matches the host FQDN.

**Tested on ESXi / VCF 9.1.2.**

## What it does

For each host, in this order:

| # | Step | How |
|---|---|---|
| 1 | Connect directly to the host as root | PowerCLI `Connect-VIServer` |
| 2 | **NTP**: replace the servers, step the clock if it is more than 5 s off, set ntpd to *Start and stop with host*, restart ntpd to force the sync | PowerCLI |
| 3 | **DNS / FQDN**: host name + domain name (from the FQDN), static DNS servers, search domain | PowerCLI `Set-VMHostNetwork` |
| 4 | **Standard vSwitch with a single uplink**: keeps one vmnic (first active NIC with link up, or `-UplinkToKeep`), removes the others; port groups with their own failover order go back to inheriting it from the vSwitch | PowerCLI |
| 5 | **Certificate regeneration** (`/sbin/generate-certificates`), done *after* the host name change so the CN = new FQDN. The old certificate is copied to `/tmp/certbak` | SSH (plink) |
| 6 | **Restart the Management Agents** (`services.sh restart`) | SSH (plink) |
| 7 | **Reconnect** to the host (by FQDN if it resolves, otherwise by the address given) | PowerCLI |
| 8 | **Report**: NTP, DNS, certificate CN / SAN / expiry, vSwitch uplinks, shown on screen and exported to CSV, plus a transcript log | PowerCLI + TLS read on port 443 |

The TSM-SSH service is started only if needed and put back in its original state at the end, even after an error.

## Requirements

- **PowerCLI**: `Install-Module VCF.PowerCLI` (or `VMware.PowerCLI`)
- Windows PowerShell 5.1 or PowerShell 7+
- **PuTTY `plink.exe`**, recent version (0.75+ recommended), found in `PATH`, in `C:\Program Files\PuTTY`, or given with `-PlinkPath`. Not needed with `-SkipCertificate`.
- Hosts **not in lockdown mode**, root login allowed.
- A **valid licence on the hosts** (see Troubleshooting).
- The root password must not contain a double quote (`"`): plink cannot receive it reliably.
- The clock of the machine running the script must be correct: it is used to step the host clock.

## Usage

Always start with `-WhatIf` on a single host.

```powershell
# One host, given on the command line (dry run)
.\Set-EsxiBaseline.ps1 -EsxHost 192.0.2.11 -HostFqdn esx01.example.local `
    -NtpServers ntp1.example.local -DnsServers 192.0.2.5 -WhatIf

# Several hosts on the command line (same order for -EsxHost and -HostFqdn)
.\Set-EsxiBaseline.ps1 -EsxHost 192.0.2.11,192.0.2.12 `
    -HostFqdn esx01.example.local,esx02.example.local `
    -NtpServers ntp1.example.local,ntp2.example.local -DnsServers 192.0.2.5,192.0.2.6

# All hosts from a CSV
.\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv `
    -NtpServers ntp1.example.local,ntp2.example.local -DnsServers 192.0.2.5,192.0.2.6

# NTP / DNS / vSwitch only (certificate done by hand afterwards)
.\Set-EsxiBaseline.ps1 -HostCsv .\hosts.csv -NtpServers ntp1.example.local -DnsServers 192.0.2.5 -SkipCertificate
```

If `-EsxHost` already holds FQDNs, `-HostFqdn` can be left out.

### CSV format

See [`hosts.example.csv`](hosts.example.csv):

```csv
Server,FQDN
192.0.2.11,esx01.example.local
```

- `Server`: IP or name used for the first connection.
- `FQDN`: target name. `esx01.example.local` gives host name `esx01` and domain `example.local`.

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-HostCsv` | | CSV file with `Server`, `FQDN` columns |
| `-EsxHost` / `-HostFqdn` | | Hosts given on the command line instead of the CSV |
| `-NtpServers` | *(mandatory)* | NTP servers |
| `-DnsServers` | *(mandatory)* | DNS servers |
| `-SearchDomains` | domain of the FQDN | DNS search domains |
| `-VSwitchName` | `vSwitch0` | Standard vSwitch to reduce to one uplink |
| `-UplinkToKeep` | auto | vmnic to keep (auto = first active NIC with link up) |
| `-Credential` | prompt | Root credentials, the same for all hosts |
| `-PlinkPath` | auto | Full path to `plink.exe` |
| `-SkipCertificate` | off | Skip steps 5 to 7 |
| `-ClockStepThresholdSec` | `5` | Step the host clock when the offset is larger than this |
| `-ReconnectTimeoutSec` | `600` | How long to wait for the host after the agents restart |
| `-ReportPath` / `-LogPath` | `.\ESXi-Report_<date>.csv` / `.\ESXi-Baseline_<date>.log` | Output files |

`-WhatIf` is supported: it shows every change without applying it.

## Output

At the end, four tables (NTP, DNS, Certificate, vSwitch) and a list of errors per host.
Check before commissioning in VCF:

- `NtpdRunning = True` and `ClockOffsetS` close to 0
- `FQDN` as expected, forward **and reverse** DNS records exist for each host
- `CN_Matches = True` (certificate CN = FQDN)
- `Uplinks` shows a single vmnic

## Troubleshooting

| Error | Cause | Fix |
|---|---|---|
| `Current license or ESXi version prohibits execution of the requested operation` | The host licence makes the API read-only (free licence, expired evaluation, no licence) | License the host. On ESXi 9 there are no 25-character keys: use a private licence file (`esxcli licensing credential add` / `esxcli licensing entitlement add`) or VCF Operations |
| `can not enable/disable this ruleset, it is owned by system service` | On ESXi 8/9 the *NTP Client* firewall ruleset belongs to ntpd | Already handled: those lines are commented out in the script, the ruleset opens when ntpd starts |
| `plink could not connect` | SSH blocked (lockdown mode), wrong password, or an old plink that does not show SHA-256 fingerprints | Check lockdown mode and the password, update PuTTY |

## Notes and limits

- Removing an uplink and restarting the Management Agents cause a short network interruption. Run it on hosts with no running VMs.
- While plink runs, the root password is on its command line: other administrators logged on to the same machine could see it in the process list.
- The certificate backup in `/tmp/certbak` is lost at the next reboot.
- The script does not cover the other VCF commissioning prerequisites (vSAN disks, network pools, VLANs, hardware compatibility...).

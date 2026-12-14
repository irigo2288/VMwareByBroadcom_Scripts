# New-VcfOpsCustomGroups.ps1

Creates **dynamic** custom groups in VCF Operations based on the value of a vCenter custom attribute set on VMs.

- One group per code. An attribute can hold several codes separated by spaces (`-Separator`).
- Group rule: property condition `CONTAINS <code>` (default, `-Operator`), with `autoResolveMembership`, so future VMs join automatically.
- Idempotent: existing groups (same name) are skipped.
- Member object type is configurable: vCenter VMs (`VMWARE` / `VirtualMachine`, default) or another adapter, e.g. *Virtual Machine (aggregated)* from the Aggregator Adapter.
- Authentication: local, Active Directory / LDAP (`-AuthSource`) or VCF 9 VIDB token (`-VidbToken`).

## Usage

```powershell
# 1. Find the object type keys (e.g. aggregated VMs)
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -ListResourceKinds -Filter aggreg

# 2. Find the property key of the custom attribute on that type
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -Attribute <Name> `
    -VmAdapterKind '<AdapterKind>' -VmResourceKind '<ResourceKind>' -ShowProperties

# 3. Create the groups (dry run first)
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -Attribute <Name> -Discover `
    -VmAdapterKind '<AdapterKind>' -VmResourceKind '<ResourceKind>' -PropertyKey '<key>' -WhatIf
```

Use `-Values A,B,C` instead of `-Discover` to create groups for specific codes only (comma-separated).
Add `-SkipCertificateCheck` for self-signed certificates and `-ListAuthSources` to list authentication sources.

## Notes

- `CONTAINS` is a substring match: code `AB1` also matches `AB12`. The script warns when discovered codes overlap.
- Default property key for vCenter VMs: `summary|customTag:<Attribute>|customTagValue`.

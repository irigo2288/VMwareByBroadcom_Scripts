# New-VcfOpsCustomGroups.ps1

Creates **dynamic** custom groups in VCF Operations based on the value of a vCenter custom attribute set on VMs.

- **Author:** Valentin Collin (valentin@vcollin.com)
- **Version:** 1.1.1 (see [Changelog](#changelog))

- One group per code. An attribute can hold several codes separated by spaces (`-Separator`).
- Group rule (`-Operator TOKEN`, default): the code must be a whole item of the list, so group `AB1` does **not** pick up VMs tagged `AB12`. Built from four OR'ed rules using standard operators: `EQ <code>`, `STARTS_WITH "<code> "`, `ENDS_WITH " <code>"`, `CONTAINS " <code> "` (literal delimiter `-Delimiter`, space by default). `autoResolveMembership` is on, so future VMs join automatically.
- Other rule modes: `-Operator REGEX` (one regex rule built from `-Separator`), or any VCF Operations operator (`CONTAINS`, `EQ`, `STARTS_WITH`...) applied to the code as is.
- Idempotent: existing groups (same name) are skipped. With `-UpdateExisting`, their rules are replaced by the computed ones when they differ; manual includes/excludes and group properties are kept.
- Clean group names: `<Prefix>-<Attribute>-<code>`, with spaces and special characters replaced by `_` and doubled `_`/`-` merged. When two codes give the same name, only the first one is processed and a warning is shown.
- Member object type is configurable: vCenter VMs (`VMWARE` / `VirtualMachine`, default) or another adapter, e.g. *Virtual Machine (aggregated)* from the Aggregator Adapter.
- Authentication: local, Active Directory / LDAP (`-AuthSource`) or VCF 9 VIDB token (`-VidbToken`).

## Usage

```powershell
# Quick start: vCenter VMs, local account, dry run
.\New-VcfOpsCustomGroups.ps1 -OpsHost ops.example.local -Attribute Application -Discover -WhatIf

# 1. Find the object type keys (e.g. aggregated VMs)
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -ListResourceKinds -Filter aggreg

# 2. Find the property key of the custom attribute on that type
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -Attribute <Name> `
    -VmAdapterKind '<AdapterKind>' -VmResourceKind '<ResourceKind>' -ShowProperties

# 3. Create the groups (dry run first)
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -Attribute <Name> -Discover `
    -VmAdapterKind '<AdapterKind>' -VmResourceKind '<ResourceKind>' -PropertyKey '<key>' -WhatIf
```

Fix groups created with the old `CONTAINS` rule:

```powershell
.\New-VcfOpsCustomGroups.ps1 -OpsHost <ops.fqdn> -AuthSource <Source> -Attribute <Name> -Discover -UpdateExisting -WhatIf
```

Use `-Values A,B,C` instead of `-Discover` to create groups for specific codes only (comma-separated).
Add `-SkipCertificateCheck` for self-signed certificates and `-ListAuthSources` to list authentication sources.

## Notes

- `CONTAINS` is a substring match: code `AB1` also matches `AB12`. The script warns when codes overlap; use the default `TOKEN` mode instead.
- `-UpdateExisting` replaces **all** rules of the group, including rules added by hand in the UI. Run with `-WhatIf` and `-Verbose` first to see the old and new rules.
- Since 1.1.0 group names are cleaned: a code with special characters (e.g. `SAP/X`) gives a new name (`SAP_X`), so a group created by 1.0.0 under the raw name is not found and a new one is created.
- Default property key for vCenter VMs: `summary|customTag:<Attribute>|customTagValue`.

## Changelog

| Version | Date | Changes |
|---|---|---|
| 1.1.1 | 2026-12-15 | Documentation: help, code comments and console messages translated to English; `.PARAMETER` help, author and changelog added. No change to the groups or rules created |
| 1.1.0 | 2026-12-14 | Default rule `TOKEN` (exact code match), `-Delimiter`, `-UpdateExisting`, clean group names with collision check |
| 1.0.0 | 2026-12-14 | First version: dynamic custom groups from a vCenter custom attribute, multi-code values, standard or aggregated VMs, local / AD / VIDB login |

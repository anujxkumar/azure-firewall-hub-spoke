# Rule design worksheet

Fill this in before writing any rule. One row per flow.

| # | Collection group | Type | Name | Source | Destination | Protocol/Port or FQDN | Action | Business reason | Owner |
|---|---|---|---|---|---|---|---|---|---|
| 1 | rcg-network | Network | dns-to-dc | 10.1.0.0/16, 10.2.0.0/16 | 10.0.2.4 | UDP/TCP 53 | Allow | Name resolution | IT |
| 2 | rcg-network | Network | app-to-sql | 10.1.1.0/24 | 10.2.1.0/24 | TCP 1433 | Allow | App tier to DB | App team |
| 3 | rcg-network | Network | onprem-to-app | 10.10.0.0/16 | 10.1.1.0/24 | TCP 443 | Allow | Users to app | App team |
| 4 | rcg-application | Application | windows-update | 10.1.0.0/16, 10.2.0.0/16 | FQDN tag: WindowsUpdate | HTTPS | Allow | Patching | IT |
| 5 | rcg-application | Application | azure-monitor | 10.0.0.0/8 | *.ods.opinsights.azure.com, *.oms.opinsights.azure.com | HTTPS 443 | Allow | Monitoring agent | IT |
| 6 | rcg-dnat | DNAT | sftp-in | <partner IP> | <fw public IP>:22 | TCP → 10.1.1.10:22 | DNAT | Partner file drop | App team |

## Rules of thumb
- Use **IP groups** for repeated address sets (spokes, on-prem, domain controllers).
- Use **FQDN tags** and **service tags** instead of hand-maintained IP lists.
- Every rule has an owner and a reason. Review quarterly; delete rules with zero hits for 90 days.
- Temporary "allow any" rules carry an expiry date in the name, e.g. `tmp-migration-allow-any-2026-12-31`.

# Azure Firewall in a hub-spoke network

> **Use this when:** you need central, stateful inspection and logging for traffic between spokes, to/from on-prem (VPN/ExpressRoute) and to/from the internet, using Azure's native firewall.
> **Platforms:** Azure Firewall (Basic / Standard / Premium), Firewall Policy, VNet peering, UDRs, Log Analytics  ·  **Effort:** 1–2 days incl. rule design  ·  **Risk:** Medium–High (routing changes affect all traffic)
>
> **Try it:** [Interactive simulation: Azure hub-and-spoke network](https://anujxkumar.github.io/azure.html), practise the console steps in a safe, modelled environment.

> [!NOTE]
> **In plain words:** In Azure, a company's servers usually live in several separate networks, called spokes. This guide puts one security guard, Azure Firewall, in a central hub network, so all traffic between spokes, to the office and to the internet passes one checkpoint that can allow it, block it and keep a log.
>
> **Who it helps:** Anyone building or tidying an Azure network who wants one place to control and see traffic.  
> **What you end up with:** A hub firewall with clear rules, routing that sends traffic through it, and logs you can search.  
> **Real-world size:** 1–2 days including rule design. Routing changes affect all traffic, so the change is planned carefully.

**At a glance**

```mermaid
flowchart LR
  OP["On-prem<br/>VPN or ExpressRoute"] --> GW["Hub gateway"]
  subgraph Hub["Hub VNet"]
    GW --> FW["Azure Firewall<br/>+ Firewall Policy"]
  end
  S1["Spoke 1"] -- "UDR 0.0.0.0/0" --> FW
  S2["Spoke 2"] -- "UDR 0.0.0.0/0" --> FW
  FW --> NET["Internet<br/>SNAT and DNAT"]
  FW -.-> LA["Log Analytics"]
```

| Method | Path |
|---|---|
| Azure PowerShell | [`scripts/powershell/Deploy-AzFirewallHub.ps1`](scripts/powershell/Deploy-AzFirewallHub.ps1) |
| Azure CLI | [`scripts/cli/deploy-azfw-hub.sh`](scripts/cli/deploy-azfw-hub.sh) |
| Terraform | [`terraform/`](terraform/) |
| Rule design worksheet | [`docs/rule-design.md`](docs/rule-design.md) |
| Log queries (KQL) | [`docs/kql-queries.md`](docs/kql-queries.md) |

---

## See it in action

[![Azure hub-and-spoke simulation: the project brief and guided steps](https://anujxkumar.github.io/assets/shot-azure-brief.jpg)](https://anujxkumar.github.io/azure.html)

*Azure hub-and-spoke simulation: the project brief and guided steps. The simulation uses a fictional company (Contoso) and runs in your browser. [Try it yourself](https://anujxkumar.github.io/azure.html) (free, no sign-up).*

## Contents
- [1. Overview & scope](#1-overview--scope)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning](#3-planning)
- [4. Deployment / configuration](#4-deployment--configuration)
- [5. Validation & testing](#5-validation--testing)
- [6. Rollback](#6-rollback)
- [7. Common pitfalls (from Microsoft documentation)](#7-common-pitfalls-from-microsoft-documentation)
- [8. Lessons learned (apply on every build)](#8-lessons-learned-apply-on-every-build)
- [References](#references)

## 1. Overview & scope

~~~mermaid
flowchart TB
  INET((Internet))
  subgraph HUB["Hub VNet 10.0.0.0/16"]
    AZFW["Azure Firewall<br/>AzureFirewallSubnet 10.0.1.0/26<br/>private IP 10.0.1.4"]
    VGW["VPN Gateway<br/>GatewaySubnet 10.0.255.0/27"]
  end
  S1["Spoke 1 – App<br/>10.1.0.0/16"]
  S2["Spoke 2 – Data<br/>10.2.0.0/16"]
  OP["On-prem 10.10.0.0/16"]
  INET <--> AZFW
  S1 <-->|peering + UDR 0.0.0.0/0 → 10.0.1.4| AZFW
  S2 <-->|peering + UDR 0.0.0.0/0 → 10.0.1.4| AZFW
  OP <--> VGW
  VGW -->|GatewaySubnet UDR: spokes → 10.0.1.4| AZFW
~~~

**In scope:** hub VNet and firewall subnets, Azure Firewall + Firewall Policy, DNAT/network/application rules, spoke peering, UDRs for spoke-to-spoke, spoke-to-internet and on-prem-to-spoke inspection, DNS proxy, diagnostics and KQL.
**Out of scope:** Virtual WAN secured hubs, third-party NVAs (see [azure-fortigate-nva-ha](https://github.com/anujxkumar/azure-fortigate-nva-ha) and [azure-sonicwall-nsv-nva](https://github.com/anujxkumar/azure-sonicwall-nsv-nva)).

---

## 2. Review / discovery
| Collect | Why |
|---|---|
| Every VNet/subnet and its purpose | Spoke list, UDR scope |
| Required flows (source, destination, port, protocol, FQDN) | Rule design worksheet |
| Inbound publishing needs (RDP/HTTPS to internal hosts) | DNAT rules, or better: Bastion / Application Gateway |
| On-prem connectivity (VPN/ER) and on-prem prefixes | GatewaySubnet UDR and firewall rules |
| Compliance needs: TLS inspection, IDPS, URL categories | Premium SKU |
| Throughput estimate | Basic (≤250 Mbps) vs Standard/Premium |
| Log retention requirement | Log Analytics workspace retention |

---

## 3. Planning

### SKU choice
| Need | SKU |
|---|---|
| Small site, < 250 Mbps, basic filtering, threat intel alert-only | **Basic** (needs `AzureFirewallManagementSubnet` + a second public IP) |
| Production: FQDN filtering, threat intel deny, DNS proxy, web categories | **Standard** |
| IDPS, TLS inspection, URL filtering | **Premium** (policy tier must match) |

### Subnets
| Subnet | Size | Rules |
|---|---|---|
| `AzureFirewallSubnet` | **/26** minimum | Exact name; no NSG; no custom route table except for documented forced-tunneling designs |
| `AzureFirewallManagementSubnet` | /26 | Basic SKU, or forced tunneling / Management NIC |
| `GatewaySubnet` | /27 | For VPN/ER; UDR pointing spoke prefixes to the firewall |

### Routing design
| Route table | Associated to | Routes |
|---|---|---|
| `rt-spokes` | every spoke workload subnet | `0.0.0.0/0 → firewall private IP`; **disable gateway route propagation** so on-prem routes don't bypass the firewall |
| `rt-gateway` | GatewaySubnet | each spoke prefix (e.g. `10.1.0.0/16`, `10.2.0.0/16`) → firewall private IP. **Never** 0.0.0.0/0 here |

### Policy structure
One Firewall Policy, rule collection groups by priority:

| Priority | Group | Contents |
|---|---|---|
| 100 | `rcg-dnat` | Inbound DNAT (keep minimal) |
| 200 | `rcg-network` | Spoke↔spoke, on-prem↔spoke, infrastructure (DNS, NTP, AD) |
| 300 | `rcg-application` | Outbound FQDN / FQDN-tag rules (Windows Update, Azure services) |

Rules are processed DNAT → Network → Application. Within each type, collections run by priority.

---

## 4. Deployment / configuration
### Run it (pick one method)
Each method builds Phases 1–4 below (hub, policy, firewall, spoke routes). Phase 5–6 are deliberate manual steps.

**Azure PowerShell** with [`Deploy-AzFirewallHub.ps1`](scripts/powershell/Deploy-AzFirewallHub.ps1) (see its `param()` block for the SKU tier):
```powershell
Connect-AzAccount
.\scripts\powershell\Deploy-AzFirewallHub.ps1 -ResourceGroup rg-hub-network -Location eastus `
    -HubPrefix '10.0.0.0/16' -FwSubnetPrefix '10.0.1.0/26' `
    -SpokePrefixes '10.1.0.0/16','10.2.0.0/16' -OnPremPrefixes '10.10.0.0/16' `
    -SpokeSubnetIds '<spoke-subnet-resource-id-1>','<spoke-subnet-resource-id-2>'
```
**Azure CLI** with [`deploy-azfw-hub.sh`](scripts/cli/deploy-azfw-hub.sh): set `RG`, location and prefixes at the top, then `bash scripts/cli/deploy-azfw-hub.sh`. It reads the firewall private IP back (`FWIP`) and uses it for the route tables.

**Terraform** in [`terraform/`](terraform/): copy [`terraform.tfvars.example`](terraform/terraform.tfvars.example) to `terraform.tfvars` (`tier`, `hub_prefix`, `firewall_subnet_prefix`, `spokes`, on-prem prefixes), then:
```bash
cd terraform && terraform init && terraform plan -out azfw.tfplan && terraform apply azfw.tfplan
```
Before you run any of them, fill in the flow worksheet in [`docs/rule-design.md`](docs/rule-design.md); afterwards use [`docs/kql-queries.md`](docs/kql-queries.md) to check the logs.

### Phase 1: Hub network
1. Create the hub VNet with `AzureFirewallSubnet` (/26) and, if needed, `GatewaySubnet` (/27) and `AzureFirewallManagementSubnet` (/26).
2. Create a Log Analytics workspace for firewall logs.

### Phase 2: Firewall Policy
3. Create the Firewall Policy (tier = firewall SKU), threat intelligence = **Deny** (Standard/Premium), **DNS proxy enabled**.
4. Add the rule collection groups and the rules from your worksheet ([`docs/rule-design.md`](docs/rule-design.md)).

### Phase 3: Firewall
5. Create a Standard public IP (static, zone-redundant).
6. Deploy Azure Firewall (zones 1, 2, 3) attached to the policy. This takes about 10 minutes. Record the **private IP** (usually the 4th address of the subnet, e.g. `10.0.1.4`).
7. Enable diagnostic settings → Log Analytics, **resource-specific** tables (AZFWNetworkRule, AZFWApplicationRule, AZFWNatRule, AZFWThreatIntel, AZFWDnsQuery).

### Phase 4: Spokes
8. Peer each spoke with the hub: hub side **Allow forwarded traffic** (+ *Allow gateway transit* if there's a VPN gateway); spoke side **Allow forwarded traffic** (+ *Use remote gateways*).
9. Create `rt-spokes` with `0.0.0.0/0 → 10.0.1.4`, propagation disabled, and associate it to every spoke subnet.
10. Point spoke VNets' DNS servers to the firewall private IP (DNS proxy), so FQDN network rules resolve consistently.

### Phase 5: On-prem traffic through the firewall (if VPN/ER exists)
11. Create `rt-gateway` with one route per spoke prefix → firewall IP, and associate it to GatewaySubnet.
12. Add network rules for on-prem ↔ spoke flows.

### Premium: TLS inspection and IDPS (when required)
1. Create an intermediate CA certificate (from your enterprise PKI) and store it in Key Vault; give the firewall policy's user-assigned identity *Key Vault Secrets User* on it.
2. Firewall Policy → **TLS inspection** → select the Key Vault certificate; deploy the root CA to clients (GPO/Intune) so they trust re-signed certificates.
3. Firewall Policy → **IDPS** → mode **Alert** first; review AZFWIdpsSignature for a week, then switch to **Alert and Deny** and add bypasses only for confirmed false positives.
4. Enable TLS inspection per application rule (not globally), and exclude categories you must not decrypt (for example health or finance sites).

### Phase 6: Cut over safely
13. Apply `rt-spokes` to **one** test subnet first, validate, then roll it out subnet by subnet.

---

## 5. Validation & testing
| # | Test | Expected | How |
|---|---|---|---|
| 1 | Spoke VM → internet allowed FQDN | Works | `Invoke-WebRequest https://www.microsoft.com` |
| 2 | Spoke VM → non-allowed FQDN | Blocked (deny log entry) | `curl https://example.org` |
| 3 | Spoke1 → Spoke2 on allowed port | Works | `Test-NetConnection 10.2.1.4 -Port 1433` |
| 4 | Spoke1 → Spoke2 on other port | Blocked | Same, different port |
| 5 | On-prem → spoke | Works only for allowed flows | From an on-prem host |
| 6 | Effective routes on a spoke NIC | 0.0.0.0/0 → VirtualAppliance 10.0.1.4 | Portal → NIC → Effective routes |
| 7 | Logs | Entries in AZFWNetworkRule / AZFWApplicationRule | KQL in [`docs/kql-queries.md`](docs/kql-queries.md) |
| 8 | DNAT | External client reaches the published service | From outside, firewall public IP:port |

---

## 6. Rollback
1. **Fast:** dissociate `rt-spokes` / `rt-gateway` from subnets. Traffic returns to system routes immediately (the firewall is bypassed).
2. Rule problems: revert the policy (keep a JSON export of every policy version).
3. Removing the firewall resource only after the routes are gone.

---

## 7. Common pitfalls (from Microsoft documentation)
| # | Pitfall | Effect | Prevention |
|---|---|---|---|
| P1 | 0.0.0.0/0 UDR on GatewaySubnet | Breaks VPN/ER | Only specific spoke prefixes on GatewaySubnet |
| P2 | Spoke route table with gateway propagation enabled | On-prem traffic bypasses the firewall (asymmetric) | Disable BGP/gateway route propagation on spoke route tables |
| P3 | DNAT plus a 0.0.0.0/0 UDR on the target subnet | Asymmetric return path | DNAT traffic returns via the firewall automatically (SNAT); don't add host routes that bypass it |
| P4 | FQDN in network rules without DNS proxy | Inconsistent name resolution, rule misses | Enable DNS proxy and point VNets to the firewall |
| P5 | AzureFirewallSubnet smaller than /26 | Deployment or scale-out fails | /26 exactly or larger |
| P6 | Policy tier different from firewall SKU | Deployment fails | Same tier for both |
| P7 | Overly broad "any any" rules during migration left in place | Firewall adds cost without protection | Time-box temporary rules; review allow-any hits weekly |
| P8 | Private ranges outside RFC1918 (e.g. 100.64/10) | Firewall SNATs them | Configure **Private IP ranges (SNAT)** in the policy |

## 8. Lessons learned (apply on every build)
1. Build the **flow worksheet** before the firewall. The rules are only as good as the discovery.
2. Roll routes out **subnet by subnet**; dissociating a route table is the instant rollback.
3. Turn on resource-specific diagnostic tables from day one; they make KQL much simpler.
4. Prefer Bastion and Application Gateway over DNAT for RDP/HTTPS publishing.

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Azure Firewall log: `Action: Deny. Reason: No rule matched`**: Traffic reached the firewall but no network or application rule allows it.
- **Spoke VMs lose internet access after adding a 0.0.0.0/0 route to Azure Firewall**: Missing application/network rules, or DNS not allowed through the firewall.
- **Asymmetric routing: connections time out through Azure Firewall**: Return traffic bypasses the firewall; add matching UDRs on both sides (including GatewaySubnet).
- **Azure Firewall forced tunneling needs `AzureFirewallManagementSubnet`**: Management traffic must keep its own path to the internet.
- **DNAT rule not working on Azure Firewall**: Public IP, translated address/port, or network rule order.

## References
**Microsoft Learn: Azure Firewall**
- [Azure Firewall overview](https://learn.microsoft.com/azure/firewall/overview)
- [Deploy Azure Firewall with PowerShell](https://learn.microsoft.com/azure/firewall/deploy-ps)
- [Deploy Azure Firewall with Azure CLI](https://learn.microsoft.com/azure/firewall/deploy-cli)
- [Deploy Azure Firewall in a hybrid network](https://learn.microsoft.com/azure/firewall/tutorial-hybrid-portal)
- [Azure Firewall policy overview](https://learn.microsoft.com/azure/firewall-manager/policy-overview)
- [Azure Firewall Premium features (TLS inspection, IDPS)](https://learn.microsoft.com/azure/firewall/premium-features)
- [Azure Firewall Premium certificates](https://learn.microsoft.com/azure/firewall/premium-certificates)
- [Azure Firewall DNS settings (DNS proxy)](https://learn.microsoft.com/azure/firewall/dns-settings)
- [Forced tunneling and the management NIC](https://learn.microsoft.com/azure/firewall/forced-tunneling)
- [SNAT private IP ranges](https://learn.microsoft.com/azure/firewall/snat-private-range)
- [Monitor Azure Firewall (resource-specific logs)](https://learn.microsoft.com/azure/firewall/monitor-firewall)

**Microsoft Learn: networking**
- [Hub-spoke network topology in Azure](https://learn.microsoft.com/azure/architecture/networking/architecture/hub-spoke)
- [Virtual network traffic routing (UDRs)](https://learn.microsoft.com/azure/virtual-network/virtual-networks-udr-overview)
- [Diagnose a VM routing problem (effective routes)](https://learn.microsoft.com/azure/virtual-network/diagnose-network-routing-problem)
- [Virtual network peering](https://learn.microsoft.com/azure/virtual-network/virtual-network-peering-overview)

**Terraform (azurerm)**
- [azurerm_firewall](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/firewall)
- [azurerm_firewall_policy](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/firewall_policy)
- [azurerm_firewall_policy_rule_collection_group](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/firewall_policy_rule_collection_group)
- [azurerm_route_table](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/route_table)
- [azurerm_virtual_network_peering](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/virtual_network_peering)

resource "azurerm_resource_group" "hub" {
  name     = "rg-hub-firewall"
  location = var.location
}

# ---------------- Hub network ----------------
resource "azurerm_virtual_network" "hub" {
  name                = "vnet-hub"
  location            = azurerm_resource_group.hub.location
  resource_group_name = azurerm_resource_group.hub.name
  address_space       = [var.hub_prefix]
}

resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet" # exact name, /26 minimum, no NSG
  resource_group_name  = azurerm_resource_group.hub.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.firewall_subnet_prefix]
}

resource "azurerm_public_ip" "fw" {
  name                = "pip-azfw"
  location            = azurerm_resource_group.hub.location
  resource_group_name = azurerm_resource_group.hub.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
}

resource "azurerm_log_analytics_workspace" "law" {
  name                = "law-hub-fw"
  location            = azurerm_resource_group.hub.location
  resource_group_name = azurerm_resource_group.hub.name
  sku                 = "PerGB2018"
  retention_in_days   = 90
}

# ---------------- Policy ----------------
resource "azurerm_firewall_policy" "hub" {
  name                     = "afwp-hub"
  location                 = azurerm_resource_group.hub.location
  resource_group_name      = azurerm_resource_group.hub.name
  sku                      = var.tier
  threat_intelligence_mode = "Deny"

  dns {
    proxy_enabled = true
  }
}

locals {
  spoke_prefixes = [for s in var.spokes : s.prefix]
}

resource "azurerm_firewall_policy_rule_collection_group" "network" {
  name               = "rcg-network"
  firewall_policy_id = azurerm_firewall_policy.hub.id
  priority           = 200

  network_rule_collection {
    name     = "allow-network"
    priority = 200
    action   = "Allow"

    rule {
      name                  = "app-to-sql"
      protocols             = ["TCP"]
      source_addresses      = ["10.1.1.0/24"]
      destination_addresses = ["10.2.1.0/24"]
      destination_ports     = ["1433"]
    }

    rule {
      name                  = "onprem-to-app"
      protocols             = ["TCP"]
      source_addresses      = var.onprem_prefixes
      destination_addresses = ["10.1.1.0/24"]
      destination_ports     = ["443"]
    }
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "application" {
  name               = "rcg-application"
  firewall_policy_id = azurerm_firewall_policy.hub.id
  priority           = 300

  application_rule_collection {
    name     = "allow-web"
    priority = 300
    action   = "Allow"

    rule {
      name             = "windows-update"
      source_addresses = local.spoke_prefixes
      destination_fqdn_tags = ["WindowsUpdate"]
      protocols {
        type = "Https"
        port = 443
      }
      protocols {
        type = "Http"
        port = 80
      }
    }

    rule {
      name              = "microsoft-web"
      source_addresses  = local.spoke_prefixes
      destination_fqdns = ["*.microsoft.com"]
      protocols {
        type = "Https"
        port = 443
      }
    }
  }
}

# ---------------- Firewall ----------------
resource "azurerm_firewall" "hub" {
  name                = "azfw-hub"
  location            = azurerm_resource_group.hub.location
  resource_group_name = azurerm_resource_group.hub.name
  sku_name            = "AZFW_VNet"
  sku_tier            = var.tier
  firewall_policy_id  = azurerm_firewall_policy.hub.id
  zones               = ["1", "2", "3"]

  ip_configuration {
    name                 = "ipconfig1"
    subnet_id            = azurerm_subnet.firewall.id
    public_ip_address_id = azurerm_public_ip.fw.id
  }

  depends_on = [
    azurerm_firewall_policy_rule_collection_group.network,
    azurerm_firewall_policy_rule_collection_group.application
  ]
}

resource "azurerm_monitor_diagnostic_setting" "fw" {
  name                           = "diag-azfw"
  target_resource_id             = azurerm_firewall.hub.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.law.id
  log_analytics_destination_type = "Dedicated" # resource-specific AZFW* tables

  enabled_log {
    category_group = "allLogs"
  }
}

# ---------------- Spokes ----------------
resource "azurerm_virtual_network" "spoke" {
  for_each            = var.spokes
  name                = format("vnet-spoke-%s", each.key)
  location            = azurerm_resource_group.hub.location
  resource_group_name = azurerm_resource_group.hub.name
  address_space       = [each.value.prefix]
  dns_servers         = [azurerm_firewall.hub.ip_configuration[0].private_ip_address] # DNS proxy
}

resource "azurerm_subnet" "spoke" {
  for_each             = var.spokes
  name                 = "snet-workload"
  resource_group_name  = azurerm_resource_group.hub.name
  virtual_network_name = azurerm_virtual_network.spoke[each.key].name
  address_prefixes     = [each.value.subnet_prefix]
}

resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  for_each                     = var.spokes
  name                         = format("hub-to-%s", each.key)
  resource_group_name          = azurerm_resource_group.hub.name
  virtual_network_name         = azurerm_virtual_network.hub.name
  remote_virtual_network_id    = azurerm_virtual_network.spoke[each.key].id
  allow_forwarded_traffic      = true
  allow_virtual_network_access = true
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  for_each                     = var.spokes
  name                         = format("%s-to-hub", each.key)
  resource_group_name          = azurerm_resource_group.hub.name
  virtual_network_name         = azurerm_virtual_network.spoke[each.key].name
  remote_virtual_network_id    = azurerm_virtual_network.hub.id
  allow_forwarded_traffic      = true
  allow_virtual_network_access = true
}

resource "azurerm_route_table" "spokes" {
  name                          = "rt-spokes"
  location                      = azurerm_resource_group.hub.location
  resource_group_name           = azurerm_resource_group.hub.name
  bgp_route_propagation_enabled = false

  route {
    name                   = "default-to-fw"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = azurerm_firewall.hub.ip_configuration[0].private_ip_address
  }
}

resource "azurerm_subnet_route_table_association" "spoke" {
  for_each       = var.spokes
  subnet_id      = azurerm_subnet.spoke[each.key].id
  route_table_id = azurerm_route_table.spokes.id
}

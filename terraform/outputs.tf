output "firewall_private_ip" {
  value = azurerm_firewall.hub.ip_configuration[0].private_ip_address
}

output "firewall_public_ip" {
  value = azurerm_public_ip.fw.ip_address
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.law.id
}

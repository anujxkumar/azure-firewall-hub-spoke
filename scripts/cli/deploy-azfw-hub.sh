#!/usr/bin/env bash
# Hub VNet + Azure Firewall (Standard) + policy + sample rules + spoke route table, with Azure CLI.
# Usage: RG=rg-hub LOC=eastus ./deploy-azfw-hub.sh
set -eo pipefail
for v in RG LOC; do
  if [ -z "$(printenv $v)" ]; then echo "Set $v first"; exit 1; fi
done
az extension add -n azure-firewall --upgrade -o none

az group create -n "$RG" -l "$LOC" -o none
az network vnet create -g "$RG" -n vnet-hub --address-prefixes 10.0.0.0/16 \
  --subnet-name AzureFirewallSubnet --subnet-prefixes 10.0.1.0/26 -o none
az network public-ip create -g "$RG" -n pip-azfw --sku Standard --allocation-method Static --zone 1 2 3 -o none

# Policy: threat intel deny, DNS proxy on
az network firewall policy create -g "$RG" -n afwp-hub --sku Standard \
  --threat-intel-mode Deny --enable-dns-proxy true -o none

az network firewall policy rule-collection-group create -g "$RG" --policy-name afwp-hub \
  -n rcg-network --priority 200 -o none
az network firewall policy rule-collection-group collection add-filter-collection -g "$RG" \
  --policy-name afwp-hub --rcg-name rcg-network -n allow-network --collection-priority 200 \
  --action Allow --rule-name app-to-sql --rule-type NetworkRule \
  --source-addresses 10.1.1.0/24 --destination-addresses 10.2.1.0/24 \
  --destination-ports 1433 --ip-protocols TCP -o none

az network firewall policy rule-collection-group create -g "$RG" --policy-name afwp-hub \
  -n rcg-application --priority 300 -o none
az network firewall policy rule-collection-group collection add-filter-collection -g "$RG" \
  --policy-name afwp-hub --rcg-name rcg-application -n allow-web --collection-priority 300 \
  --action Allow --rule-name microsoft-web --rule-type ApplicationRule \
  --source-addresses 10.1.0.0/16 10.2.0.0/16 --protocols Https=443 --target-fqdns "*.microsoft.com" -o none

echo "Deploying Azure Firewall (about 10 minutes)..."
az network firewall create -g "$RG" -n azfw-hub --sku AZFW_VNet --tier Standard \
  --firewall-policy afwp-hub --zones 1 2 3 -o none
az network firewall ip-config create -g "$RG" -f azfw-hub -n ipconfig1 \
  --public-ip-address pip-azfw --vnet-name vnet-hub -o none

FWIP=$(az network firewall show -g "$RG" -n azfw-hub --query "ipConfigurations[0].privateIPAddress" -o tsv)
echo "Firewall private IP: $FWIP"

az network route-table create -g "$RG" -n rt-spokes --disable-bgp-route-propagation true -o none
az network route-table route create -g "$RG" --route-table-name rt-spokes -n default-to-fw \
  --address-prefix 0.0.0.0/0 --next-hop-type VirtualAppliance --next-hop-ip-address "$FWIP" -o none

echo "Associate rt-spokes to ONE spoke subnet first, for example:"
echo "  az network vnet subnet update -g <spoke-rg> --vnet-name <spoke-vnet> -n <subnet> --route-table $(az network route-table show -g $RG -n rt-spokes --query id -o tsv)"

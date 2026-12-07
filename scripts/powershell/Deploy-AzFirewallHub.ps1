<#
.SYNOPSIS
  Deploy a hub VNet with Azure Firewall (Standard) + Firewall Policy, sample rule collection groups,
  diagnostics to Log Analytics, and a spoke route table that sends 0.0.0.0/0 to the firewall.

.NOTES
  Requires Az.Network, Az.OperationalInsights, Az.Monitor. Run Connect-AzAccount first.
  Route tables are created but only associated to the spoke subnets you pass in -SpokeSubnetIds,
  so you can cut over one subnet at a time.

.EXAMPLE
  .\Deploy-AzFirewallHub.ps1 -ResourceGroup rg-hub -Location eastus -SpokePrefixes 10.1.0.0/16,10.2.0.0/16
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]   $ResourceGroup,
    [Parameter(Mandatory)] [string]   $Location,
    [string]   $HubPrefix      = '10.0.0.0/16',
    [string]   $FwSubnetPrefix = '10.0.1.0/26',
    [string[]] $SpokePrefixes  = @('10.1.0.0/16','10.2.0.0/16'),
    [string[]] $OnPremPrefixes = @('10.10.0.0/16'),
    [string[]] $SpokeSubnetIds = @(),
    [ValidateSet('Standard','Premium')] [string] $Tier = 'Standard'
)
$ErrorActionPreference = 'Stop'
New-AzResourceGroup -Name $ResourceGroup -Location $Location -Force | Out-Null

# --- Hub VNet ---
$fwSn = New-AzVirtualNetworkSubnetConfig -Name 'AzureFirewallSubnet' -AddressPrefix $FwSubnetPrefix
$hub  = New-AzVirtualNetwork -Name 'vnet-hub' -ResourceGroupName $ResourceGroup -Location $Location -AddressPrefix $HubPrefix -Subnet $fwSn -Force

# --- Log Analytics ---
$law = New-AzOperationalInsightsWorkspace -ResourceGroupName $ResourceGroup -Name 'law-hub-fw' -Location $Location -Sku PerGB2018

# --- Firewall Policy ---
$dns    = New-AzFirewallPolicyDnsSetting -EnableProxy
$policy = New-AzFirewallPolicy -Name 'afwp-hub' -ResourceGroupName $ResourceGroup -Location $Location -SkuTier $Tier -ThreatIntelMode Deny -DnsSetting $dns

# Network rules
$rDns = New-AzFirewallPolicyNetworkRule -Name 'spokes-to-dns' -Protocol UDP,TCP -SourceAddress $SpokePrefixes -DestinationAddress '10.0.2.4' -DestinationPort 53
$rS2S = New-AzFirewallPolicyNetworkRule -Name 'app-to-sql' -Protocol TCP -SourceAddress '10.1.1.0/24' -DestinationAddress '10.2.1.0/24' -DestinationPort 1433
$rOp  = New-AzFirewallPolicyNetworkRule -Name 'onprem-to-app' -Protocol TCP -SourceAddress $OnPremPrefixes -DestinationAddress '10.1.1.0/24' -DestinationPort 443
$netColl = New-AzFirewallPolicyFilterRuleCollection -Name 'allow-network' -Priority 200 -Rule $rDns, $rS2S, $rOp -ActionType Allow

# Application rules
$rWu  = New-AzFirewallPolicyApplicationRule -Name 'windows-update' -SourceAddress $SpokePrefixes -FqdnTag 'WindowsUpdate'
$rMs  = New-AzFirewallPolicyApplicationRule -Name 'microsoft-web' -SourceAddress $SpokePrefixes -Protocol 'Https:443' -TargetFqdn '*.microsoft.com'
$appColl = New-AzFirewallPolicyFilterRuleCollection -Name 'allow-web' -Priority 300 -Rule $rWu, $rMs -ActionType Allow

$rcgNet = New-AzFirewallPolicyRuleCollectionGroup -Name 'rcg-network' -Priority 200 -RuleCollection $netColl -FirewallPolicyObject $policy
$rcgApp = New-AzFirewallPolicyRuleCollectionGroup -Name 'rcg-application' -Priority 300 -RuleCollection $appColl -FirewallPolicyObject $policy

# --- Public IP + Firewall ---
$pip = New-AzPublicIpAddress -Name 'pip-azfw' -ResourceGroupName $ResourceGroup -Location $Location -Sku Standard -AllocationMethod Static -Zone 1,2,3 -Force
Write-Host 'Deploying Azure Firewall (about 10 minutes)...' -ForegroundColor Cyan
$fw = New-AzFirewall -Name 'azfw-hub' -ResourceGroupName $ResourceGroup -Location $Location -VirtualNetwork $hub -PublicIpAddress $pip -FirewallPolicyId $policy.Id -SkuName AZFW_VNet -SkuTier $Tier -Zone 1,2,3
$fwIp = $fw.IpConfigurations[0].PrivateIPAddress
Write-Host "Firewall private IP: $fwIp" -ForegroundColor Green

# --- Diagnostics (resource-specific tables) ---
$logs = New-AzDiagnosticSettingLogSettingsObject -Enabled $true -CategoryGroup 'allLogs'
New-AzDiagnosticSetting -Name 'diag-azfw' -ResourceId $fw.Id -WorkspaceId $law.ResourceId -Log $logs -LogAnalyticsDestinationType Dedicated | Out-Null

# --- Spoke route table: 0.0.0.0/0 -> firewall, no gateway propagation ---
$rt = New-AzRouteTable -Name 'rt-spokes' -ResourceGroupName $ResourceGroup -Location $Location -DisableBgpRoutePropagation -Force
$rt | Add-AzRouteConfig -Name 'default-to-fw' -AddressPrefix '0.0.0.0/0' -NextHopType VirtualAppliance -NextHopIpAddress $fwIp | Set-AzRouteTable | Out-Null

# --- GatewaySubnet route table: spoke prefixes -> firewall (only if a VPN/ER gateway exists) ---
$rtGw = New-AzRouteTable -Name 'rt-gateway' -ResourceGroupName $ResourceGroup -Location $Location -Force
$i = 0
foreach ($p in $SpokePrefixes) {
    $i++
    $rtGw | Add-AzRouteConfig -Name "spoke$i-to-fw" -AddressPrefix $p -NextHopType VirtualAppliance -NextHopIpAddress $fwIp | Out-Null
}
$rtGw | Set-AzRouteTable | Out-Null

# --- Associate rt-spokes to the subnets you chose (one at a time is safest) ---
foreach ($id in $SpokeSubnetIds) {
    $parts = $id -split '/'
    $vnet  = Get-AzVirtualNetwork -ResourceGroupName $parts[4] -Name $parts[8]
    $sn    = $vnet.Subnets | Where-Object Name -eq $parts[10]
    $sn.RouteTable = $rt
    $vnet | Set-AzVirtualNetwork | Out-Null
    Write-Host "Associated rt-spokes to $($parts[10])"
}
Write-Host 'Next: peer spokes (Allow forwarded traffic), set spoke DNS to the firewall IP, associate rt-gateway to GatewaySubnet if used.'

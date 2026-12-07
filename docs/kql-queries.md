# KQL queries for Azure Firewall (resource-specific tables)

## Denied traffic in the last hour
~~~kusto
AZFWNetworkRule
| where TimeGenerated > ago(1h) and Action == "Deny"
| summarize Hits = count() by SourceIp, DestinationIp, DestinationPort, Protocol
| order by Hits desc
~~~

## Application rule hits by FQDN
~~~kusto
AZFWApplicationRule
| where TimeGenerated > ago(24h)
| summarize Hits = count() by Fqdn, Action, RuleCollection, Rule
| order by Hits desc
~~~

## Threat intelligence hits
~~~kusto
AZFWThreatIntel
| where TimeGenerated > ago(7d)
| project TimeGenerated, SourceIp, DestinationIp, DestinationPort, Fqdn, ThreatDescription, Action
~~~

## DNAT activity
~~~kusto
AZFWNatRule
| where TimeGenerated > ago(24h)
| summarize count() by SourceIp, DestinationIp, DestinationPort, TranslatedIp, TranslatedPort
~~~

## Rules with no hits (find dead rules; compare against the exported policy)
~~~kusto
union AZFWNetworkRule, AZFWApplicationRule
| where TimeGenerated > ago(90d)
| summarize LastHit = max(TimeGenerated) by RuleCollection, Rule
~~~

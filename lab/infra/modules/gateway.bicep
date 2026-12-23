// APIM, its logs, and the rate limits from Part 1 for all APIs.
param location string
param suffix string
param publisherEmail string

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'law-ratelimit-${suffix}'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: 'apim-ratelimit-${suffix}'
  location: location
  sku: { name: 'Developer', capacity: 1 }
  identity: { type: 'SystemAssigned' }
  properties: { publisherName: 'Rate limit lab', publisherEmail: publisherEmail }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'gateway-logs'
  scope: apim
  properties: {
    workspaceId: logs.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      { category: 'GatewayLogs', enabled: true }
      { category: 'GatewayLlmLogs', enabled: true } // token counts for model APIs
    ]
  }
}

// The toolkit's own policy, included with one line for all APIs.
resource fragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'rate-limits'
  properties: { format: 'rawxml', value: loadTextContent('../../../policies/rate-limits.xml') }
}

resource globalPolicy 'Microsoft.ApiManagement/service/policies@2024-05-01' = {
  parent: apim
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><include-fragment fragment-id="rate-limits" /></inbound><backend><forward-request /></backend><outbound /><on-error /></policies>'
  }
  dependsOn: [ fragment ]
}

output apimName string = apim.name
output gatewayUrl string = apim.properties.gatewayUrl
output logsName string = logs.name

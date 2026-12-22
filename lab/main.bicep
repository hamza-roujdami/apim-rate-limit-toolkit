// LAB ONLY. Creates a small classic APIM instance with made-up APIs to test the toolkit.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param publisherEmail string = 'lab@example.com'

var suffix = uniqueString(resourceGroup().id)

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'law-ratelimit-${suffix}'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: 'apim-ratelimit-${suffix}'
  location: location
  sku: { name: 'Developer', capacity: 1 }
  properties: { publisherName: 'Rate limit lab', publisherEmail: publisherEmail }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'gateway-logs'
  scope: apim
  properties: {
    workspaceId: logs.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [ { category: 'GatewayLogs', enabled: true } ]
  }
}

output apimName string = apim.name
output workspaceId string = logs.properties.customerId

// ---- Toolkit under test: the shipped fragment, included with one line at All APIs scope ----
param includeRateLimits bool = true

resource fragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'rate-limits'
  properties: { format: 'rawxml', value: loadTextContent('../policies/rate-limits.xml') }
}

resource globalPolicy 'Microsoft.ApiManagement/service/policies@2024-05-01' = {
  parent: apim
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound>${includeRateLimits ? '<include-fragment fragment-id="rate-limits" />' : ''}</inbound><backend><forward-request /></backend><outbound /><on-error /></policies>'
  }
  dependsOn: [ fragment ]
}

// ---- Made-up APIs. APIM answers most of them itself, so no backend is needed. ----
var apis = [
  { id: 'orders-api', operations: [ 'list-orders', 'get-order', 'get-invoice' ], key: true, base: true, status: 200 }
  { id: 'Chat-API', operations: [ 'chat-completions' ], key: true, base: true, status: 200 } // different case from the limits list
  { id: 'reports-api', operations: [ 'get-report' ], key: true, base: true, status: 200 } // not in the limits list: default applies
  { id: 'open-api', operations: [ 'get-item' ], key: false, base: true, status: 200 } // no subscription key needed
  { id: 'status-api', operations: [ 'get-status' ], key: false, base: true, status: 200 } // exempt
  { id: 'nobase-api', operations: [ 'get-item' ], key: true, base: false, status: 200 } // missing <base />: skips All APIs policy
  { id: 'busy-backend', operations: [ 'get-item' ], key: false, base: false, status: 429 } // plays an overloaded backend
]
var operations = flatten(map(apis, a => map(a.operations, o => { api: a.id, op: o })))

resource api 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for a in apis: {
  parent: apim
  name: a.id
  properties: { displayName: a.id, path: a.id, protocols: [ 'https' ], subscriptionRequired: a.key }
}]

resource operation 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for o in operations: {
  name: '${apim.name}/${o.api}/${o.op}'
  properties: { displayName: o.op, method: 'GET', urlTemplate: '/${o.op}' }
  dependsOn: [ api ]
}]

resource apiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = [for (a, i) in apis: {
  parent: api[i]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound>${a.base ? '<base />' : ''}<return-response><set-status code="${a.status}" reason="Lab" /></return-response></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
}]

// A real backend call that returns 429, to tell backend 429s from APIM 429s.
resource partnerApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: 'partner-api'
  properties: { displayName: 'partner-api', path: 'partner-api', protocols: [ 'https' ], subscriptionRequired: true, serviceUrl: '${apim.properties.gatewayUrl}/busy-backend' }
}
resource partnerOp 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: partnerApi
  name: 'get-item'
  properties: { displayName: 'get-item', method: 'GET', urlTemplate: '/get-item' }
}

resource callers 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = [for c in [ 'app-a', 'app-b' ]: {
  parent: apim
  name: c
  properties: { displayName: c, scope: '/apis', state: 'active' }
}]

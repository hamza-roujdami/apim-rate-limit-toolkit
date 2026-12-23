// The REST APIs and MCP servers. APIM answers most of the REST APIs itself, so no backend is needed.
param apimName string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = { name: apimName }

var apis = [
  { id: 'orders-api', operations: [ 'list-orders', 'get-order', 'get-invoice' ], key: true, base: true, status: 200 }
  { id: 'Chat-API', operations: [ 'chat-completions' ], key: true, base: true, status: 200 } // different case from the limits list
  { id: 'reports-api', operations: [ 'get-report' ], key: true, base: true, status: 200 } // not in the limits list: default applies
  { id: 'open-api', operations: [ 'get-item' ], key: false, base: true, status: 200 } // open to anyone, on purpose
  { id: 'status-api', operations: [ 'get-status' ], key: false, base: true, status: 200 } // exempt
  { id: 'nobase-api', operations: [ 'get-item' ], key: true, base: false, status: 200 } // missing <base />: skips All APIs policy
  { id: 'busy-backend', operations: [ 'get-item' ], key: false, base: false, status: 429 } // plays an overloaded backend
]

// Made-up answers, so the agents have something to read.
var answers = {
  'orders-api': '{"orderId":"ORD-1001","status":"shipped","trackingCode":"TRK-7731"}'
  'reports-api': '{"report":"daily-orders","orders":42,"late":3}'
}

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
    value: '<policies><inbound>${a.base ? '<base />' : ''}<return-response><set-status code="${a.status}" reason="Lab" />${contains(answers, a.id) ? '<set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>${answers[a.id]}</set-body>' : ''}</return-response></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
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

// ---- MCP servers: one built from a REST API, one external ----
resource ordersMcp 'Microsoft.ApiManagement/service/apis@2025-09-01-preview' = {
  parent: apim
  name: 'orders-mcp'
  properties: {
    type: 'mcp'
    displayName: 'orders-mcp'
    path: 'orders-mcp'
    protocols: [ 'https' ]
    subscriptionRequired: true
    #disable-next-line BCP037
    mcpTools: [ { name: 'get_order', description: 'Get an order', operationId: '${apim.id}/apis/orders-api/operations/get-order' } ]
  }
  dependsOn: [ operation ]
}

resource docsBackend 'Microsoft.ApiManagement/service/backends@2025-09-01-preview' = {
  parent: apim
  name: 'docs-mcp-backend'
  properties: { url: 'https://learn.microsoft.com/api', protocol: 'http' }
}

resource docsMcp 'Microsoft.ApiManagement/service/apis@2025-09-01-preview' = {
  parent: apim
  name: 'docs-mcp'
  properties: {
    type: 'mcp'
    displayName: 'docs-mcp'
    path: 'docs-mcp'
    protocols: [ 'https' ]
    subscriptionRequired: true
    #disable-next-line BCP037
    backendId: docsBackend.name
    mcpProperties: { transportType: 'streamable' }
  }
}

// This server is outside our control, so remove the caller's key and token first.
resource docsMcpPolicy 'Microsoft.ApiManagement/service/apis/policies@2025-09-01-preview' = {
  parent: docsMcp
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><base /><set-header name="Ocp-Apim-Subscription-Key" exists-action="delete" /><set-header name="Authorization" exists-action="delete" /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
}

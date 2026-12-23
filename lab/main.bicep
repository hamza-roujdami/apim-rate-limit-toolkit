// LAB ONLY. Creates a small classic APIM instance with made-up APIs to test the toolkit.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param publisherEmail string = 'lab@example.com'
param modelName string = 'gpt-4.1-mini'
param modelVersion string = '2025-04-14'
param secondModelName string = 'gpt-5.4-mini'
param secondModelVersion string = '2026-03-17'

@description('Your Entra object ID. Gives you the Foundry User role, needed to create the Foundry agent.')
param userObjectId string = ''

@description('Object ID of the Foundry agent. foundry_agent.py prints it after it creates the agent.')
param foundryAgentId string = ''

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
  { id: 'orders-api', operations: [ 'list-orders', 'get-order', 'get-invoice' ], key: false, base: true, status: 200 }
  { id: 'Chat-API', operations: [ 'chat-completions' ], key: true, base: true, status: 200 } // different case from the limits list
  { id: 'reports-api', operations: [ 'get-report' ], key: false, base: true, status: 200 } // not in the limits list: default applies
  { id: 'open-api', operations: [ 'get-item' ], key: false, base: true, status: 200 } // no subscription key needed
  { id: 'status-api', operations: [ 'get-status' ], key: false, base: true, status: 200 } // exempt
  { id: 'nobase-api', operations: [ 'get-item' ], key: true, base: false, status: 200 } // missing <base />: skips All APIs policy
  { id: 'busy-backend', operations: [ 'get-item' ], key: false, base: false, status: 429 } // plays an overloaded backend
]
// Made-up answers for the two APIs that the agents use.
var answers = {
  'orders-api': '{"orderId":"ORD-1001","status":"shipped","trackingCode":"TRK-7731"}'
  'reports-api': '{"report":"daily-orders","orders":42,"late":3}'
}
var operations = flatten(map(apis, a => map(a.operations, o => { api: a.id, op: o })))

resource api 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for a in apis: {
  parent: apim
  name: a.id
  properties: { displayName: a.id, path: a.id, protocols: [ 'https' ], subscriptionRequired: a.key }
  dependsOn: [ signInFragment ] // never leave an API open without the sign-in check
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
    value: '<policies><inbound>${contains(answers, a.id) ? '<set-variable name="allowed-agents" value="${allowedAgents[a.id]}" /><include-fragment fragment-id="agent-sign-in" />' : ''}${a.base ? '<base />' : ''}<return-response><set-status code="${a.status}" reason="Lab" />${contains(answers, a.id) ? '<set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>${answers[a.id]}</set-body>' : ''}</return-response></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
  dependsOn: [ signInFragment ]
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

// ---- AI models: a real Foundry model behind two APIs ----
resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: 'fdy-ratelimit-${suffix}'
  location: location
  kind: 'AIServices'
  sku: { name: 'S0' }
  identity: { type: 'SystemAssigned' }
  properties: { customSubDomainName: 'fdy-ratelimit-${suffix}', publicNetworkAccess: 'Enabled', disableLocalAuth: true, allowProjectManagement: true }
}

resource model 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundry
  name: 'lab-model'
  sku: { name: 'GlobalStandard', capacity: 50 }
  properties: { model: { format: 'OpenAI', name: modelName, version: modelVersion } }
}

resource secondModel 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundry
  name: 'lab-model-2'
  sku: { name: 'GlobalStandard', capacity: 50 }
  properties: { model: { format: 'OpenAI', name: secondModelName, version: secondModelVersion } }
  dependsOn: [ model ]
}

// APIM calls the models with its managed identity (Cognitive Services OpenAI User).
resource modelAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: foundry
  name: guid(foundry.id, apim.id, 'openai-user')
  properties: {
    principalId: apim.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  }
}

resource tokenFragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'token-limits'
  properties: { format: 'rawxml', value: loadTextContent('../policies/token-limits.xml') }
}

var modelApis = [ 'model-api', 'assistant-api' ] // own token limit, default token limit

resource modelApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for id in modelApis: {
  parent: apim
  name: id
  properties: { displayName: id, path: id, protocols: [ 'https' ], subscriptionRequired: false, serviceUrl: '${foundry.properties.endpoint}openai/v1' }
  dependsOn: [ signInFragment ]
}]

resource chatOperation 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for (id, i) in modelApis: {
  parent: modelApi[i]
  name: 'chat-completions'
  properties: { displayName: 'chat-completions', method: 'POST', urlTemplate: '/chat/completions' }
}]

resource modelPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = [for (id, i) in modelApis: {
  parent: modelApi[i]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><set-variable name="allowed-agents" value="${allowedAgents[id]}" /><include-fragment fragment-id="agent-sign-in" /><base /><include-fragment fragment-id="token-limits" /><authentication-managed-identity resource="https://cognitiveservices.azure.com" /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
  dependsOn: [ tokenFragment, signInFragment ]
}]

// Log token counts only. Prompts and answers are not logged.
resource monitorLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'azuremonitor'
  properties: { loggerType: 'azureMonitor', isBuffered: true }
}

resource tokenLogs 'Microsoft.ApiManagement/service/apis/diagnostics@2025-09-01-preview' = [for id in modelApis: {
  name: '${apim.name}/${id}/azuremonitor'
  properties: {
    loggerId: monitorLogger.id
    sampling: { samplingType: 'fixed', percentage: 100 }
    largeLanguageModel: { logs: 'enabled' }
  }
  dependsOn: [ modelApi ]
}]

// ---- MCP servers: one built from a REST API, one external ----
resource ordersMcp 'Microsoft.ApiManagement/service/apis@2025-09-01-preview' = {
  parent: apim
  name: 'orders-mcp'
  properties: {
    type: 'mcp'
    displayName: 'orders-mcp'
    path: 'orders-mcp'
    protocols: [ 'https' ]
    subscriptionRequired: false
    #disable-next-line BCP037
    mcpTools: [ { name: 'get_order', description: 'Get an order', operationId: '${apim.id}/apis/orders-api/operations/get-order' } ]
  }
  dependsOn: [ operation, signInFragment ]
}

resource ordersMcpPolicy 'Microsoft.ApiManagement/service/apis/policies@2025-09-01-preview' = {
  parent: ordersMcp
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><set-variable name="allowed-agents" value="${allowedAgents['orders-mcp']}" /><include-fragment fragment-id="agent-sign-in" /><base /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
  dependsOn: [ signInFragment ]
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

// ---- Agents: both sign in to APIM with Entra identities. No keys. ----
// 1. Agent Framework agent on Container Apps: model-api + orders-mcp + reports-api
// 2. Foundry agent (created by foundry_agent.py): assistant-api + orders-mcp
var agentAudience = 'https://cognitiveservices.azure.com'

// Who may call each API without a subscription key. orders-api is here because orders-mcp calls it with the agent's token.
var ordersAgents = join(filter([ agentApp.identity.principalId, foundryAgentId ], id => !empty(id)), ',')
var allowedAgents = {
  'model-api': agentApp.identity.principalId
  'reports-api': agentApp.identity.principalId
  'orders-mcp': ordersAgents
  'orders-api': ordersAgents
  'assistant-api': project.identity.principalId // Foundry calls models with the project's identity
}

// Checks the token, then the list above, then gives each agent its own limit counter (rl-caller).
resource signInFragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'agent-sign-in'
  properties: {
    format: 'rawxml'
    value: replace(replace('''<fragment>
  <choose>
    <when condition="@(context.Subscription == null)">
      <validate-azure-ad-token tenant-id="TENANT" failed-validation-httpcode="401" output-token-variable-name="agent-token">
        <audiences><audience>AUDIENCE</audience></audiences>
      </validate-azure-ad-token>
      <set-variable name="rl-caller" value="@(((Jwt)context.Variables["agent-token"]).Claims.GetValueOrDefault("oid", "unknown"))" />
      <choose>
        <when condition="@(!((string)context.Variables["allowed-agents"]).Split(',').Contains((string)context.Variables["rl-caller"]))">
          <return-response><set-status code="403" reason="Agent not allowed" /></return-response>
        </when>
      </choose>
    </when>
  </choose>
</fragment>''', 'TENANT', tenant().tenantId), 'AUDIENCE', agentAudience)
  }
}

resource agentEnv 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-ratelimit-${suffix}'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: { customerId: logs.properties.customerId, sharedKey: logs.listKeys().primarySharedKey }
    }
  }
}

// Installs its packages at start, so no container registry is needed. Fine for a lab, not for production.
resource agentApp 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'ca-orders-agent'
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    managedEnvironmentId: agentEnv.id
    template: {
      containers: [
        {
          name: 'agent'
          image: 'docker.io/library/python:3.13-slim'
          command: [ 'sh', '-c', 'pip install -q --no-cache-dir --root-user-action=ignore agent-framework-core==1.29.0 agent-framework-openai==1.19.1 mcp==2.3.0 \'tenacity>=9.1.4,<10\' azure-identity && echo "$AGENT_CODE" | base64 -d > /tmp/agent.py && exec python -u /tmp/agent.py' ]
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: [
            { name: 'AGENT_CODE', value: loadFileAsBase64('agent.py') }
            { name: 'APIM_URL', value: apim.properties.gatewayUrl }
            { name: 'MODEL', value: model.name }
            { name: 'INTERVAL_SECONDS', value: '300' }
          ]
        }
      ]
      scale: { minReplicas: 1, maxReplicas: 1 }
    }
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: foundry
  name: 'agents'
  location: location
  identity: { type: 'SystemAssigned' }
  properties: { displayName: 'Rate limit lab agents' }
  dependsOn: [ secondModel ]
}

resource modelConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-04-01-preview' = {
  parent: project
  name: 'apim-models'
  properties: {
    category: 'ApiManagement'
    target: '${apim.properties.gatewayUrl}/assistant-api'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    #disable-next-line BCP037
    audience: agentAudience
    isSharedToAll: true
    metadata: {
      deploymentInPath: 'false'
      models: string([ { name: secondModel.name, properties: { model: { name: secondModelName, version: secondModelVersion, format: 'OpenAI' } } } ])
    }
  }
}

resource mcpConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-04-01-preview' = {
  parent: project
  name: 'apim-orders-mcp'
  properties: {
    #disable-next-line BCP036
    category: 'RemoteTool'
    target: '${apim.properties.gatewayUrl}/orders-mcp/mcp'
    #disable-next-line BCP036
    authType: 'AgenticIdentityToken' // the agent's own identity
    #disable-next-line BCP037
    audience: agentAudience
    isSharedToAll: true
    metadata: { type: 'custom_MCP' }
  }
  dependsOn: [ modelConnection ]
}

resource foundryUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(userObjectId)) {
  scope: foundry
  name: guid(foundry.id, userObjectId, 'foundry-user')
  properties: {
    principalId: userObjectId
    principalType: 'User'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
  }
}

output projectEndpoint string = 'https://${foundry.properties.customSubDomainName}.services.ai.azure.com/api/projects/${project.name}'
output foundryModel string = '${modelConnection.name}/${secondModel.name}'
output gatewayUrl string = apim.properties.gatewayUrl
output allowedFoundryAgentId string = foundryAgentId

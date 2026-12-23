// LAB ONLY. Creates a small classic APIM instance with made-up APIs to test the toolkit.
targetScope = 'resourceGroup'
extension microsoftGraphV1 // creates the two Entra apps, see bicepconfig.json

param location string = resourceGroup().location
param publisherEmail string = 'lab@example.com'
param modelName string = 'gpt-4.1-mini'
param modelVersion string = '2025-04-14'
param secondModelName string = 'gpt-5.4-mini'
param secondModelVersion string = '2026-03-17'

@description('Your Entra object ID. Lets test.py sign in as you, and gives you the Foundry User role to create the Foundry agent.')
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
resource fragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'rate-limits'
  properties: { format: 'rawxml', value: loadTextContent('../../policies/rate-limits.xml') }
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

// ---- Made-up APIs. APIM answers most of them itself, so no backend is needed. ----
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
  properties: { format: 'rawxml', value: loadTextContent('../../policies/token-limits.xml') }
}

var modelApis = [ 'model-api', 'assistant-api' ] // own token limit, default token limit

resource modelApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for id in modelApis: {
  parent: apim
  name: id
  properties: { displayName: id, path: id, protocols: [ 'https' ], subscriptionRequired: true, serviceUrl: '${foundry.properties.endpoint}openai/v1' }
}]

resource chatOperation 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for (id, i) in modelApis: {
  parent: modelApi[i]
  name: 'chat-completions'
  properties: { displayName: 'chat-completions', method: 'POST', urlTemplate: '/chat/completions' }
}]

// By default APIM passes the caller's key on to the backend. Remove it before the call leaves APIM.
var dropKey = '<set-header name="Ocp-Apim-Subscription-Key" exists-action="delete" />'

resource modelPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = [for (id, i) in modelApis: {
  parent: modelApi[i]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><base /><include-fragment fragment-id="token-limits" /><include-fragment fragment-id="content-safety" />${dropKey}<authentication-managed-identity resource="https://cognitiveservices.azure.com" /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
  dependsOn: [ tokenFragment, safetyFragment ]
}]

// Content Safety is part of the same Foundry resource. APIM calls it with its managed identity (Cognitive Services User).
resource safetyBackend 'Microsoft.ApiManagement/service/backends@2025-09-01-preview' = {
  parent: apim
  name: 'content-safety'
  properties: {
    url: foundry.properties.endpoint
    protocol: 'http'
    #disable-next-line BCP037
    credentials: { managedIdentity: { resource: 'https://cognitiveservices.azure.com' } }
  }
}

resource safetyAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: foundry
  name: guid(foundry.id, apim.id, 'content-safety')
  properties: {
    principalId: apim.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a97b65f3-24c7-4388-baec-2e87135dc908')
  }
}

resource safetyFragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'content-safety'
  properties: { format: 'rawxml', value: loadTextContent('../policies/content-safety.xml') }
  dependsOn: [ safetyBackend ]
}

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

resource docsMcpPolicy 'Microsoft.ApiManagement/service/apis/policies@2025-09-01-preview' = {
  parent: docsMcp
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '<policies><inbound><base />${dropKey}<set-header name="Authorization" exists-action="delete" /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
  }
}

// ---- Who are you? 1. External apps ----
// app-a can only send a key. app-b sends its key and a Microsoft Entra token, which is what Microsoft recommends.
// Each key only opens the APIs in its own product.
var externalApps = [
  { name: 'app-a', product: 'external-apps', title: 'External apps: key only', apis: [ 'orders-api', 'reports-api', 'Chat-API', 'nobase-api', 'partner-api' ] }
  { name: 'app-b', product: 'external-apps-entra', title: 'External apps: key and Entra token', apis: [ 'orders-api', 'reports-api', 'model-api', 'orders-mcp', 'docs-mcp' ] }
]
var externalLinks = flatten(map(externalApps, a => map(a.apis, id => { product: a.product, api: id })))

resource externalProduct 'Microsoft.ApiManagement/service/products@2024-05-01' = [for a in externalApps: {
  parent: apim
  name: a.product
  properties: { displayName: a.title, subscriptionRequired: true, approvalRequired: true, state: 'published' }
}]

resource externalProductApi 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = [for l in externalLinks: {
  name: '${apim.name}/${l.product}/${l.api}'
  dependsOn: [ externalProduct, externalEntraPolicy, api, partnerApi, modelApi, ordersMcp, docsMcp ]
}]

resource callers 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = [for (a, i) in externalApps: {
  parent: apim
  name: a.name
  properties: { displayName: a.name, scope: externalProduct[i].id, state: 'active' }
  dependsOn: [ externalEntraPolicy ]
}]

resource externalEntraPolicy 'Microsoft.ApiManagement/service/products/policies@2024-05-01' = {
  parent: externalProduct[1]
  name: 'policy'
  properties: { format: 'rawxml', value: signInPolicy }
  dependsOn: [ signInFragment ]
}

// app-b in Microsoft Entra. It trusts the managed identity below, so the running app stores no password or certificate.
// test.py also signs in as app-b, from your computer, with a certificate that is valid for one day.
resource appB 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: 'apim-ratelimit-app-b-${suffix}'
  displayName: 'APIM rate limit lab: app-b (${suffix})'
  signInAudience: 'AzureADMyOrg'
}

resource appBTrust 'Microsoft.Graph/applications/federatedIdentityCredentials@v1.0' = {
  name: '${appB.uniqueName}/container-app'
  issuer: '${environment().authentication.loginEndpoint}${tenant().tenantId}/v2.0'
  subject: appBIdentity.properties.principalId
  audiences: [ 'api://AzureADTokenExchange' ]
}

resource appBPrincipal 'Microsoft.Graph/servicePrincipals@v1.0' = { appId: appB.appId }

resource appBIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-ratelimit-app-b-${suffix}'
  location: location
}

// Both apps run on Container Apps, but they play apps that live outside Azure.
resource externalContainer 'Microsoft.App/containerApps@2024-03-01' = [for (a, i) in externalApps: {
  name: 'ca-${a.name}'
  location: location
  identity: a.name == 'app-b' ? { type: 'UserAssigned', userAssignedIdentities: { '${appBIdentity.id}': {} } } : { type: 'None' }
  properties: {
    managedEnvironmentId: agentEnv.id
    configuration: { secrets: [ { name: 'apim-key', value: callers[i].listSecrets().primaryKey } ] }
    template: {
      containers: [
        {
          name: 'app'
          image: 'docker.io/library/python:3.13-slim'
          command: [ 'sh', '-c', '${a.name == 'app-b' ? 'pip install -q --no-cache-dir --root-user-action=ignore azure-identity && ' : ''}echo "$APP_CODE" | base64 -d > /tmp/app.py && exec python -u /tmp/app.py' ]
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: concat([
            { name: 'APP_CODE', value: loadFileAsBase64('../app/external_app.py') }
            { name: 'APIM_URL', value: apim.properties.gatewayUrl }
            { name: 'APIM_KEY', secretRef: 'apim-key' }
            { name: 'INTERVAL_SECONDS', value: '300' }
          ], a.name == 'app-b' ? [
            { name: 'ENTRA_APP_ID', value: appB.appId }
            { name: 'TENANT_ID', value: tenant().tenantId }
            { name: 'IDENTITY_CLIENT_ID', value: appBIdentity.properties.clientId }
            { name: 'TOKEN_AUDIENCE', value: tokenAudience }
          ] : [])
        }
      ]
      scale: { minReplicas: 1, maxReplicas: 1 }
    }
  }
}]

// ---- Who are you? 2. Agents: a Microsoft Entra token made for this APIM, no keys ----
// Agent Framework agent on Container Apps, and a Foundry agent created by foundry_agent.py.
var tokenAudience = 'api://${tenant().tenantId}/apim-ratelimit-${suffix}'
var azureCli = '04b07795-8ddb-461a-bbee-02f9e1bf7b46'

// The Entra app that stands for this APIM. Tokens made for it don't work anywhere else.
resource gatewayApp 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: 'apim-ratelimit-${suffix}'
  displayName: 'APIM rate limit lab (${suffix})'
  signInAudience: 'AzureADMyOrg'
  identifierUris: [ tokenAudience ]
  api: {
    requestedAccessTokenVersion: 2
    // Lets test.py get a token as you, through the Azure CLI. The agents don't need this.
    oauth2PermissionScopes: [
      {
        id: guid(suffix, 'call-apis')
        value: 'call-apis'
        type: 'User'
        isEnabled: true
        adminConsentDisplayName: 'Call the lab APIs'
        adminConsentDescription: 'Call the lab APIs through API Management.'
        userConsentDisplayName: 'Call the lab APIs'
        userConsentDescription: 'Call the lab APIs through API Management.'
      }
    ]
    preAuthorizedApplications: [ { appId: azureCli, delegatedPermissionIds: [ guid(suffix, 'call-apis') ] } ]
  }
}

resource gatewayPrincipal 'Microsoft.Graph/servicePrincipals@v1.0' = { appId: gatewayApp.appId }

var agentApis = [ 'model-api', 'assistant-api', 'orders-mcp', 'orders-api', 'reports-api' ]

// The list of who may call what is in sign-in.xml. Here we only fill in the IDs.
resource signInFragment 'Microsoft.ApiManagement/service/policyFragments@2024-05-01' = {
  parent: apim
  name: 'sign-in'
  properties: {
    format: 'rawxml'
    value: reduce(
      items({
        TENANT_ID: tenant().tenantId
        APP_ID: gatewayApp.appId
        APP_URI: tokenAudience
        APP_B_ID: appBPrincipal.id
        ACA_AGENT_ID: agentApp.identity.principalId
        FOUNDRY_AGENT_ID: foundryAgentId
        FOUNDRY_PROJECT_ID: project.identity.principalId
        YOUR_ID: userObjectId
      }),
      loadTextContent('../policies/sign-in.xml'),
      (xml, word) => replace(xml, word.key, word.value)
    )
  }
}

var signInPolicy = '<policies><inbound><include-fragment fragment-id="sign-in" /><base /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'

// APIM uses a product without subscriptions for calls without a key. Its policy checks the token.
resource agentProduct 'Microsoft.ApiManagement/service/products@2024-05-01' = {
  parent: apim
  name: 'azure-agents'
  properties: { displayName: 'Azure agents: Entra token', description: 'Sign in with a Microsoft Entra token.', subscriptionRequired: false, state: 'published' }
}

resource agentProductPolicy 'Microsoft.ApiManagement/service/products/policies@2024-05-01' = {
  parent: agentProduct
  name: 'policy'
  properties: { format: 'rawxml', value: signInPolicy }
  dependsOn: [ signInFragment ]
}

resource agentLinks 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = [for id in agentApis: {
  parent: agentProduct
  name: id
  dependsOn: [ api, modelApi, ordersMcp, agentProductPolicy ] // the token check must be there before the APIs open
}]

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
            { name: 'AGENT_CODE', value: loadFileAsBase64('../app/aca_agent.py') }
            { name: 'APIM_URL', value: apim.properties.gatewayUrl }
            { name: 'TOKEN_AUDIENCE', value: tokenAudience }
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
    audience: tokenAudience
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
    audience: tokenAudience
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
output tokenAudience string = tokenAudience
output entraAppId string = gatewayApp.appId
output appBId string = appB.appId
output gatewayUrl string = apim.properties.gatewayUrl
output allowedFoundryAgentId string = foundryAgentId

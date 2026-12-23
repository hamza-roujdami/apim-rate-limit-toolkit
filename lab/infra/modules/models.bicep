// Two AI models in Foundry, each behind an API in APIM, with token limits and content safety.
param location string
param suffix string
param apimName string
param modelName string
param modelVersion string
param secondModelName string
param secondModelVersion string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = { name: apimName }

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
  properties: { format: 'rawxml', value: loadTextContent('../../../policies/token-limits.xml') }
}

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
  properties: { format: 'rawxml', value: loadTextContent('../../policies/content-safety.xml') }
  dependsOn: [ safetyBackend ]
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

output foundryName string = foundry.name
output firstDeployment string = model.name
output secondDeployment string = secondModel.name

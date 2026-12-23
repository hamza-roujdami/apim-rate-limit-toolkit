// LAB ONLY. Creates a small classic APIM instance with made-up APIs, AI models and agents, to test the toolkit.
targetScope = 'resourceGroup'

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
var tokenAudience = 'api://${tenant().tenantId}/apim-ratelimit-${suffix}' // agents ask for a token made for this APIM only

// 1. APIM, logs and rate limits
module gateway 'modules/gateway.bicep' = {
  params: { location: location, suffix: suffix, publisherEmail: publisherEmail }
}

// 2. What APIM protects: AI models, REST APIs and MCP servers
module models 'modules/models.bicep' = {
  params: {
    location: location
    suffix: suffix
    apimName: gateway.outputs.apimName
    modelName: modelName
    modelVersion: modelVersion
    secondModelName: secondModelName
    secondModelVersion: secondModelVersion
  }
}

module apis 'modules/apis.bicep' = {
  params: { apimName: gateway.outputs.apimName }
}

// 3. Who calls it, and who may call what. The agents come first, because the access list needs their identities.
module agents 'modules/agents.bicep' = {
  params: {
    location: location
    suffix: suffix
    gatewayUrl: gateway.outputs.gatewayUrl
    logsName: gateway.outputs.logsName
    foundryName: models.outputs.foundryName
    tokenAudience: tokenAudience
    acaAgentModel: models.outputs.firstDeployment
    foundryAgentModel: models.outputs.secondDeployment
    foundryModelName: secondModelName
    foundryModelVersion: secondModelVersion
    userObjectId: userObjectId
  }
}

module access 'modules/access.bicep' = {
  params: {
    location: location
    suffix: suffix
    apimName: gateway.outputs.apimName
    tokenAudience: tokenAudience
    acaAgentId: agents.outputs.acaAgentId
    foundryProjectId: agents.outputs.foundryProjectId
    foundryAgentId: foundryAgentId
    userObjectId: userObjectId
  }
  dependsOn: [ apis ]
}

module externalApps 'modules/external-apps.bicep' = {
  params: {
    location: location
    apimName: gateway.outputs.apimName
    environmentId: agents.outputs.environmentId
    tokenAudience: tokenAudience
    appBId: access.outputs.appBId
    appBIdentityName: access.outputs.appBIdentityName
  }
}

// Used by test.py, foundry_agent.py and the README
output apimName string = gateway.outputs.apimName
output gatewayUrl string = gateway.outputs.gatewayUrl
output tokenAudience string = tokenAudience
output entraAppId string = access.outputs.entraAppId
output appBId string = access.outputs.appBId
output projectEndpoint string = agents.outputs.projectEndpoint
output foundryModel string = agents.outputs.foundryModel
output allowedFoundryAgentId string = foundryAgentId

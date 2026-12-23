// The two agents: Microsoft Agent Framework on Container Apps, and the Foundry project for the Foundry agent.
// foundry_agent.py creates the Foundry agent itself.
param location string
param suffix string
param gatewayUrl string
param logsName string
param foundryName string
param tokenAudience string
param acaAgentModel string
param foundryAgentModel string
param foundryModelName string
param foundryModelVersion string
param userObjectId string

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = { name: logsName }
resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = { name: foundryName }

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
            { name: 'AGENT_CODE', value: loadFileAsBase64('../../app/aca_agent.py') }
            { name: 'APIM_URL', value: gatewayUrl }
            { name: 'TOKEN_AUDIENCE', value: tokenAudience }
            { name: 'MODEL', value: acaAgentModel }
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
}

resource modelConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-04-01-preview' = {
  parent: project
  name: 'apim-models'
  properties: {
    category: 'ApiManagement'
    target: '${gatewayUrl}/assistant-api'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    #disable-next-line BCP037
    audience: tokenAudience
    isSharedToAll: true
    metadata: {
      deploymentInPath: 'false'
      models: string([ { name: foundryAgentModel, properties: { model: { name: foundryModelName, version: foundryModelVersion, format: 'OpenAI' } } } ])
    }
  }
}

resource mcpConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-04-01-preview' = {
  parent: project
  name: 'apim-orders-mcp'
  properties: {
    #disable-next-line BCP036
    category: 'RemoteTool'
    target: '${gatewayUrl}/orders-mcp/mcp'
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

output environmentId string = agentEnv.id
output acaAgentId string = agentApp.identity.principalId
output foundryProjectId string = project.identity.principalId
output projectEndpoint string = 'https://${foundry.properties.customSubDomainName}.services.ai.azure.com/api/projects/${project.name}'
output foundryModel string = '${modelConnection.name}/${foundryAgentModel}'

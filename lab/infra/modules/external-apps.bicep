// app-a and app-b, running on Container Apps. They play apps that live outside Azure.
param location string
param apimName string
param environmentId string
param tokenAudience string
param appBId string
param appBIdentityName string

var names = [ 'app-a', 'app-b' ]

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = { name: apimName }

resource keys 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' existing = [for name in names: {
  parent: apim
  name: name
}]

resource appBIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = { name: appBIdentityName }

resource externalContainer 'Microsoft.App/containerApps@2024-03-01' = [for (name, i) in names: {
  name: 'ca-${name}'
  location: location
  identity: name == 'app-b' ? { type: 'UserAssigned', userAssignedIdentities: { '${appBIdentity.id}': {} } } : { type: 'None' }
  properties: {
    managedEnvironmentId: environmentId
    configuration: { secrets: [ { name: 'apim-key', value: keys[i].listSecrets().primaryKey } ] }
    template: {
      containers: [
        {
          name: 'app'
          image: 'docker.io/library/python:3.13-slim'
          command: [ 'sh', '-c', '${name == 'app-b' ? 'pip install -q --no-cache-dir --root-user-action=ignore azure-identity && ' : ''}echo "$APP_CODE" | base64 -d > /tmp/app.py && exec python -u /tmp/app.py' ]
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: concat([
            { name: 'APP_CODE', value: loadFileAsBase64('../../app/external_app.py') }
            { name: 'APIM_URL', value: apim.properties.gatewayUrl }
            { name: 'APIM_KEY', secretRef: 'apim-key' }
            { name: 'INTERVAL_SECONDS', value: '300' }
          ], name == 'app-b' ? [
            { name: 'ENTRA_APP_ID', value: appBId }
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

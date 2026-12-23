// Who are you? The Entra apps, the check for Entra tokens, and the products that decide who may call what.
extension microsoftGraphV1

param location string
param suffix string
param apimName string
param tokenAudience string
param acaAgentId string
param foundryProjectId string
param foundryAgentId string
param userObjectId string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = { name: apimName }

// ---- Entra tokens: made for this APIM only ----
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
        ACA_AGENT_ID: acaAgentId
        FOUNDRY_AGENT_ID: foundryAgentId
        FOUNDRY_PROJECT_ID: foundryProjectId
        YOUR_ID: userObjectId
      }),
      loadTextContent('../../policies/sign-in.xml'),
      (xml, word) => replace(xml, word.key, word.value)
    )
  }
}

var signInPolicy = '<policies><inbound><include-fragment fragment-id="sign-in" /><base /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'

// ---- External apps ----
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

resource externalEntraPolicy 'Microsoft.ApiManagement/service/products/policies@2024-05-01' = {
  parent: externalProduct[1]
  name: 'policy'
  properties: { format: 'rawxml', value: signInPolicy }
  dependsOn: [ signInFragment ]
}

resource externalProductApi 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = [for l in externalLinks: {
  name: '${apim.name}/${l.product}/${l.api}'
  dependsOn: [ externalProduct, externalEntraPolicy ]
}]

resource callers 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = [for (a, i) in externalApps: {
  parent: apim
  name: a.name
  properties: { displayName: a.name, scope: externalProduct[i].id, state: 'active' }
  dependsOn: [ externalEntraPolicy ]
}]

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

// ---- Agents: an Entra token, no key ----
var agentApis = [ 'model-api', 'assistant-api', 'orders-mcp', 'orders-api', 'reports-api' ]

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
  dependsOn: [ agentProductPolicy ] // the token check must be there before the APIs open
}]

output entraAppId string = gatewayApp.appId
output appBId string = appB.appId
output appBIdentityName string = appBIdentity.name

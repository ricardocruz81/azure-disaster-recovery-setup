// main.bicep
// Disaster Recovery Setup: Primary + Secondary regions with geo-replication,
// Traffic Manager failover, and auto-failover groups

@description('Primary Azure region')
param primaryLocation string = 'uksouth'

@description('Secondary (DR) Azure region')
param secondaryLocation string = 'ukwest'

@allowed(['dev', 'test', 'prod'])
param environment string = 'dev'

param sqlAdminLogin string
@secure()
param sqlAdminPassword string

param alertEmail string

var prefix       = 'dr-${environment}'
var uniqueSuffix = uniqueString(resourceGroup().id)

// ═══════════════════════════════════════════════════════════════════════════════
// PRIMARY REGION
// ═══════════════════════════════════════════════════════════════════════════════

// ── App Insights (shared) ─────────────────────────────────────────────────────
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: 'law-${prefix}-${uniqueSuffix}'
  location: primaryLocation
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: environment == 'prod' ? 90 : 30 }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${prefix}-${uniqueSuffix}'
  location: primaryLocation
  kind: 'web'
  properties: { Application_Type: 'web', WorkspaceResourceId: logAnalytics.id }
}

// ── Primary App Service ───────────────────────────────────────────────────────
resource primaryPlan 'Microsoft.Web/serverfarms@2022-09-01' = {
  name: 'asp-primary-${prefix}'
  location: primaryLocation
  sku: { name: environment == 'prod' ? 'P2v3' : 'B1' }
}

resource primaryApp 'Microsoft.Web/sites@2022-09-01' = {
  name: 'app-primary-${prefix}-${uniqueSuffix}'
  location: primaryLocation
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: primaryPlan.id
    httpsOnly: true
    siteConfig: {
      appSettings: [
        { name: 'APPINSIGHTS_INSTRUMENTATIONKEY', value: appInsights.properties.InstrumentationKey }
        { name: 'REGION',                         value: 'Primary (${primaryLocation})' }
        { name: 'ASPNETCORE_ENVIRONMENT',         value: environment }
      ]
    }
  }
}

// ── Primary SQL Server ────────────────────────────────────────────────────────
resource primarySqlServer 'Microsoft.Sql/servers@2022-05-01-preview' = {
  name: 'sql-primary-${prefix}-${uniqueSuffix}'
  location: primaryLocation
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
  }
}

resource primarySqlFirewall 'Microsoft.Sql/servers/firewallRules@2022-05-01-preview' = {
  parent: primarySqlServer
  name: 'AllowAzureServices'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

resource primaryDatabase 'Microsoft.Sql/servers/databases@2022-05-01-preview' = {
  parent: primarySqlServer
  name: 'db-app-${prefix}'
  location: primaryLocation
  sku: {
    name: environment == 'prod' ? 'S2' : 'Basic'
    tier: environment == 'prod' ? 'Standard' : 'Basic'
  }
  properties: { collation: 'SQL_Latin1_General_CP1_CI_AS' }
}

// ── Primary Storage (GRS = automatically geo-redundant) ───────────────────────
resource primaryStorage 'Microsoft.Storage/storageAccounts@2023-01-01' = {
  name: 'stprimary${replace(prefix,'-','')}${uniqueSuffix}'
  location: primaryLocation
  sku: { name: environment == 'prod' ? 'Standard_RAGRS' : 'Standard_LRS' }  // RA-GRS in prod
  kind: 'StorageV2'
  properties: { supportsHttpsTrafficOnly: true, minimumTlsVersion: 'TLS1_2' }
}

// ═══════════════════════════════════════════════════════════════════════════════
// SECONDARY REGION (DR Standby)
// ═══════════════════════════════════════════════════════════════════════════════

resource secondaryPlan 'Microsoft.Web/serverfarms@2022-09-01' = {
  name: 'asp-secondary-${prefix}'
  location: secondaryLocation
  sku: { name: environment == 'prod' ? 'P2v3' : 'B1' }
}

resource secondaryApp 'Microsoft.Web/sites@2022-09-01' = {
  name: 'app-secondary-${prefix}-${uniqueSuffix}'
  location: secondaryLocation
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: secondaryPlan.id
    httpsOnly: true
    siteConfig: {
      appSettings: [
        { name: 'APPINSIGHTS_INSTRUMENTATIONKEY', value: appInsights.properties.InstrumentationKey }
        { name: 'REGION',                         value: 'Secondary (${secondaryLocation})' }
        { name: 'ASPNETCORE_ENVIRONMENT',         value: environment }
      ]
    }
  }
}

// ── Secondary SQL Server (geo-replica target) ─────────────────────────────────
resource secondarySqlServer 'Microsoft.Sql/servers@2022-05-01-preview' = {
  name: 'sql-secondary-${prefix}-${uniqueSuffix}'
  location: secondaryLocation
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
  }
}

resource secondarySqlFirewall 'Microsoft.Sql/servers/firewallRules@2022-05-01-preview' = {
  parent: secondarySqlServer
  name: 'AllowAzureServices'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

// ── SQL Auto-Failover Group ───────────────────────────────────────────────────
resource failoverGroup 'Microsoft.Sql/servers/failoverGroups@2022-05-01-preview' = {
  parent: primarySqlServer
  name: 'fog-${prefix}-${uniqueSuffix}'
  properties: {
    partnerServers: [
      { id: secondarySqlServer.id }
    ]
    databases: [ primaryDatabase.id ]
    readWriteEndpoint: {
      failoverPolicy: 'Automatic'
      failoverWithDataLossGracePeriodMinutes: 60
    }
    readOnlyEndpoint: {
      failoverPolicy: 'Enabled'
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// TRAFFIC MANAGER (DNS-level failover)
// ═══════════════════════════════════════════════════════════════════════════════

resource trafficManager 'Microsoft.Network/trafficManagerProfiles@2022-04-01' = {
  name: 'tm-${prefix}-${uniqueSuffix}'
  location: 'global'
  properties: {
    trafficRoutingMethod: 'Priority'
    dnsConfig: {
      relativeName: '${prefix}-${uniqueSuffix}'
      ttl: 30  // Low TTL for fast failover DNS propagation
    }
    monitorConfig: {
      protocol: 'HTTPS'
      port: 443
      path: '/health'
      intervalInSeconds: 30
      toleratedNumberOfFailures: 2
      timeoutInSeconds: 10
    }
    endpoints: [
      {
        name: 'primary-endpoint'
        type: 'Microsoft.Network/trafficManagerProfiles/azureEndpoints'
        properties: {
          targetResourceId: primaryApp.id
          endpointStatus: 'Enabled'
          priority: 1   // Primary receives all traffic
        }
      }
      {
        name: 'secondary-endpoint'
        type: 'Microsoft.Network/trafficManagerProfiles/azureEndpoints'
        properties: {
          targetResourceId: secondaryApp.id
          endpointStatus: 'Enabled'
          priority: 2   // Secondary only receives traffic when primary is down
        }
      }
    ]
  }
}

// ── Availability Alert (triggers when primary goes down) ──────────────────────
resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-dr-${prefix}'
  location: 'global'
  properties: {
    enabled: true
    groupShortName: 'DRAlerts'
    emailReceivers: [
      { name: 'On-Call'; emailAddress: alertEmail; useCommonAlertSchema: true }
    ]
  }
}

resource primaryDownAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: 'alert-primary-down-${environment}'
  location: 'global'
  properties: {
    description: 'Fires when primary region application health check fails'
    severity: 0  // Critical
    enabled: true
    scopes: [ appInsights.id ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.MultipleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'AvailabilityDrop'
          metricName: 'availabilityResults/availabilityPercentage'
          metricNamespace: 'microsoft.insights/components'
          operator: 'LessThan'
          threshold: 100
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [ { actionGroupId: actionGroup.id } ]
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// OUTPUTS
// ═══════════════════════════════════════════════════════════════════════════════
output trafficManagerFqdn string      = trafficManager.properties.dnsConfig.fqdn
output primaryAppUrl string           = 'https://${primaryApp.properties.defaultHostName}'
output secondaryAppUrl string         = 'https://${secondaryApp.properties.defaultHostName}'
output primarySqlServer string        = primarySqlServer.properties.fullyQualifiedDomainName
output secondarySqlServer string      = secondarySqlServer.properties.fullyQualifiedDomainName
output failoverGroupName string       = failoverGroup.name
output failoverGroupEndpoint string   = failoverGroup.properties.readWriteEndpoint.failoverPolicy

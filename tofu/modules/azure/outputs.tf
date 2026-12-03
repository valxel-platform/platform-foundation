output "cluster" {
  description = "The AKS cluster: name, resource group and OIDC issuer."
  value = var.mode != "down" ? {
    name           = one(azurerm_kubernetes_cluster.plane[*].name)
    resource_group = azurerm_resource_group.plane.name
    oidc_issuer    = one(azurerm_kubernetes_cluster.plane[*].oidc_issuer_url)
  } : null
}

output "database" {
  description = "PostgreSQL flexible server: its private host name."
  value       = azurerm_postgresql_flexible_server.plane.fqdn
}

output "files" {
  description = "The artifacts share: storage account, share and NFS path (<account>.file.core.windows.net:/<account>/artifacts)."
  value = var.mode != "down" ? {
    account = one(azurerm_storage_account.files[*].name)
    share   = one(azurerm_storage_share.artifacts[*].name)
    path    = "${one(azurerm_storage_account.files[*].name)}.file.core.windows.net:/${one(azurerm_storage_account.files[*].name)}/artifacts"
  } : null
}

output "egress_ip" {
  description = "The plane's fixed egress address (customers can allowlist it)."
  value       = azurerm_public_ip.egress.ip_address
}

output "name_servers" {
  description = "Delegate the tool's domain to these."
  value       = azurerm_dns_zone.tool.name_servers
}

output "github_app_keys" {
  description = "Where to import the GitHub Apps' keys (az keyvault key import --vault-name <vault> --name <name> --protection hsm), then set var.github_app_key_versions."
  value = {
    delivery    = { vault = azurerm_key_vault.vaults["tool"].name, name = "github-app-delivery" }
    provisioner = { vault = azurerm_key_vault.vaults["provisioner"].name, name = "github-app-provisioner" }
  }
}

locals {
  app_key = {
    delivery    = var.github_app_key_versions.delivery == "" ? "" : "${azurerm_key_vault.vaults["tool"].vault_uri}keys/github-app-delivery/${var.github_app_key_versions.delivery}"
    provisioner = var.github_app_key_versions.provisioner == "" ? "" : "${azurerm_key_vault.vaults["provisioner"].vault_uri}keys/github-app-provisioner/${var.github_app_key_versions.provisioner}"
  }
  blob = "https://${azurerm_storage_account.archives.name}.blob.core.windows.net"
}

output "helm_values" {
  description = "What the chart needs from this plane (cloud.*, archives.*, github.*KmsKeyId once the keys are imported, and the Workload Identity annotations)."
  value = {
    cloud = {
      provider         = "azure"
      region           = var.location
      subscription     = data.azurerm_client_config.current.subscription_id
      keyVault         = trimsuffix(azurerm_key_vault.vaults["tool"].vault_uri, "/")
      federationIssuer = one(azurerm_kubernetes_cluster.plane[*].oidc_issuer_url)
    }
    archives = {
      checkpointBucket   = "${local.blob}/checkpoints"
      auditAnchorBucket  = "${local.blob}/anchors"
      auditArchiveBucket = "${local.blob}/audit"
    }
    github = {
      appKmsKeyId         = local.app_key.delivery
      provisionerKmsKeyId = local.app_key.provisioner
    }
    serviceAccountAnnotations = {
      for k, id in azurerm_user_assigned_identity.workloads : k => { "azure.workload.identity/client-id" = id.client_id }
    }
    # Where the agent collector sends the tool's traces and events (Application Insights). The
    # connection string only lets a sender write there; Microsoft doesn't count it as a secret.
    agentTelemetry = { traces = "appinsights", events = "appinsights", connectionString = nonsensitive(azurerm_application_insights.agents.connection_string) }
  }
}

output "data_plane" {
  description = "A product data plane on this network: the valxel-azure EnvironmentConfig's fields (platform-resources azure/) this plane decides. resourceGroup, environment and alarmActionGroup are the data plane's own."
  value = {
    subscription            = data.azurerm_client_config.current.subscription_id
    location                = var.location
    keyVaultKeyId           = azurerm_key_vault_key.keys["products"].versionless_id
    cmkIdentityId           = azurerm_user_assigned_identity.products_cmk.id
    oidcIssuer              = one(azurerm_kubernetes_cluster.plane[*].oidc_issuer_url)
    privateEndpointSubnetId = azurerm_subnet.endpoints.id
    privateDnsZones         = { for k in ["cosmos", "blob", "eventhub"] : k => azurerm_private_dns_zone.zones[k].id }
    postgresSubnetId        = azurerm_subnet.postgres.id
    postgresDnsZoneId       = azurerm_private_dns_zone.zones["postgres"].id
  }
}

output "tool_identity" {
  description = "The tool's managed identity's principal ID (for grants made elsewhere, e.g. Cost Management exports)."
  value       = azurerm_user_assigned_identity.workloads["tool"].principal_id
}

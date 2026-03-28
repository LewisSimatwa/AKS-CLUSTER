output "resource_group_name" {
  value = azurerm_resource_group.main.name
}

output "aks_cluster_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "acr_login_server" {
  description = "ACR login server URL — used when pushing images"
  value       = azurerm_container_registry.main.login_server
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.main.vault_uri
}

output "storage_account_name" {
  description = "Storage account name for Longhorn backups"
  value       = azurerm_storage_account.longhorn_backup.name
}

output "storage_account_key" {
  description = "Storage account key for Longhorn backup config"
  value       = azurerm_storage_account.longhorn_backup.primary_access_key
  sensitive   = true
}

output "storage_container_name" {
  value = azurerm_storage_container.longhorn_backup.name
}

output "connect_kubectl_command" {
  description = "Run this after terraform apply to connect kubectl to your cluster"
  value       = "az aks get-credentials --resource-group ${azurerm_resource_group.main.name} --name ${azurerm_kubernetes_cluster.main.name}"
}

# The NAT gateway, the cluster and the file share gained a count (var.mode); these keep existing state where it was.
moved {
  from = azurerm_nat_gateway.egress
  to   = azurerm_nat_gateway.egress[0]
}
moved {
  from = azurerm_nat_gateway_public_ip_association.egress
  to   = azurerm_nat_gateway_public_ip_association.egress[0]
}
moved {
  from = azurerm_subnet_nat_gateway_association.nodes
  to   = azurerm_subnet_nat_gateway_association.nodes[0]
}
moved {
  from = azurerm_kubernetes_cluster.plane
  to   = azurerm_kubernetes_cluster.plane[0]
}
moved {
  from = azurerm_kubernetes_cluster_node_pool.sandbox
  to   = azurerm_kubernetes_cluster_node_pool.sandbox[0]
}
moved {
  from = azurerm_storage_account.files
  to   = azurerm_storage_account.files[0]
}
moved {
  from = azurerm_storage_share.artifacts
  to   = azurerm_storage_share.artifacts[0]
}
moved {
  from = azurerm_private_endpoint.files
  to   = azurerm_private_endpoint.files[0]
}
moved {
  from = azurerm_private_endpoint.blob
  to   = azurerm_private_endpoint.blob[0]
}

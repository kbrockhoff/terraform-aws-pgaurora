output "snapshot_identifier" {
  description = "ARN or ID of the snapshot the cluster was restored from"
  value       = local.snapshot_identifier
}

output "source_cluster_id" {
  description = "Identifier of the source cluster. Empty when an existing snapshot was given."
  value       = module.source.cluster_id
}

output "cluster_id" {
  description = "Identifier of the restored cluster"
  value       = module.main.cluster_id
}

output "writer_endpoint" {
  description = "Writer endpoint of the restored cluster"
  value       = module.main.writer_endpoint
}

output "database_name" {
  description = "Restored database the setup ran in"
  value       = module.main.database_name
}

output "app_user_connect_arns" {
  description = "rds-db:connect ARNs for the IAM app users created in the restored database"
  value       = module.main.app_user_connect_arns
}

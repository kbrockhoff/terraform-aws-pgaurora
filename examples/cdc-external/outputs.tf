output "writer_endpoint" {
  description = "Cluster (writer) endpoint to replicate from"
  value       = module.main.writer_endpoint
}

output "cdc_publication_name" {
  description = "Publication the CDC tool subscribes to"
  value       = module.main.cdc_publication_name
}

output "cdc_replication_secret_arn" {
  description = "Secret holding the replication user's rotated credentials"
  value       = module.main.cdc_replication_secret_arn
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD"
  value       = module.main.monthly_cost_estimate
}

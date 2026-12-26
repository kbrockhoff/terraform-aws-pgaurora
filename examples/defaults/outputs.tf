output "cluster_id" {
  description = "Identifier of the Aurora PostgreSQL cluster"
  value       = module.main.cluster_id
}

output "writer_endpoint" {
  description = "Cluster (writer) endpoint"
  value       = module.main.writer_endpoint
}

output "master_secret_arn" {
  description = "ARN of the RDS-managed master user secret"
  value       = module.main.master_secret_arn
}

output "security_group_id" {
  description = "Cluster security group"
  value       = module.main.security_group_id
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD"
  value       = module.main.monthly_cost_estimate
}

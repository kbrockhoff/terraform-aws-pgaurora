output "cluster_id" {
  description = "Identifier of the Aurora PostgreSQL cluster"
  value       = module.main.cluster_id
}

output "pipeline_role_arn" {
  description = "Role for the shared workflow's role-arn input (GitHub environment variable MIGRATIONS_ROLE_ARN)"
  value       = module.migrations.pipeline_role_arn
}

output "config_parameter_name" {
  description = "Parameter for the shared workflow's config-parameter input (GitHub environment variable MIGRATIONS_CONFIG_PARAMETER)"
  value       = module.migrations.config_parameter_name
}

output "log_group_name" {
  description = "Run log group"
  value       = module.migrations.log_group_name
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD of the migration runner"
  value       = module.migrations.monthly_cost_estimate
}

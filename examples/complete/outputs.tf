output "cluster_id" {
  description = "Identifier of the Aurora PostgreSQL cluster"
  value       = module.main.cluster_id
}

output "writer_endpoint" {
  description = "Cluster (writer) endpoint"
  value       = module.main.writer_endpoint
}

output "reader_endpoint" {
  description = "Reader endpoint"
  value       = module.main.reader_endpoint
}

output "app_user_connect_arns" {
  description = "rds-db:connect ARNs for IAM app users"
  value       = module.main.app_user_connect_arns
}

output "human_user_connect_arns" {
  description = "rds-db:connect ARNs for human users"
  value       = module.main.human_user_connect_arns
}

output "password_user_secret_arns" {
  description = "Secrets for password app users"
  value       = module.main.password_user_secret_arns
}

output "alarm_topic_arn" {
  description = "Alarm and availability notification topic"
  value       = module.main.alarm_topic_arn
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD"
  value       = module.main.monthly_cost_estimate
}

output "migrations_pipeline_role_arn" {
  description = "Pipeline role for the schema migrations shared workflow"
  value       = module.migrations.pipeline_role_arn
}

output "migrations_config_parameter_name" {
  description = "Run configuration parameter for the schema migrations shared workflow"
  value       = module.migrations.config_parameter_name
}

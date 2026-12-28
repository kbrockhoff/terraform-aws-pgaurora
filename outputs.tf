# ----
# Cluster
# ----

output "cluster_id" {
  description = "Identifier of the Aurora PostgreSQL cluster"
  value       = var.enabled ? aws_rds_cluster.main[0].id : ""
}

output "cluster_arn" {
  description = "ARN of the Aurora PostgreSQL cluster"
  value       = var.enabled ? aws_rds_cluster.main[0].arn : ""
}

output "cluster_resource_id" {
  description = "Region-unique, immutable resource ID of the cluster, used in rds-db:connect IAM policies"
  value       = var.enabled ? aws_rds_cluster.main[0].cluster_resource_id : ""
}

output "writer_endpoint" {
  description = "Cluster (writer) endpoint"
  value       = var.enabled ? aws_rds_cluster.main[0].endpoint : ""
}

output "reader_endpoint" {
  description = "Load-balanced reader endpoint. Resolves to the writer when there are no readers."
  value       = var.enabled ? aws_rds_cluster.main[0].reader_endpoint : ""
}

output "port" {
  description = "Port the cluster listens on"
  value       = var.enabled ? local.db_port : null
}

output "database_name" {
  description = "Database the initial SQL setup ran in"
  value       = var.enabled ? local.setup_database : ""
}

output "engine_version_actual" {
  description = "Running engine version of the cluster"
  value       = var.enabled ? aws_rds_cluster.main[0].engine_version_actual : ""
}

output "instance_ids" {
  description = "Map of instance key (01, 02, ...) to DB instance identifier. The writer is whichever instance Aurora creates first; use cluster_endpoint for writes."
  value       = { for k, v in aws_rds_cluster_instance.main : k => v.identifier }
}

# ----
# Network
# ----

output "security_group_id" {
  description = "Security group attached to the cluster. Add ingress rules to it for additional consumers."
  value       = var.enabled ? aws_security_group.cluster[0].id : ""
}

output "subnet_ids" {
  description = "Database subnet IDs the cluster is placed in"
  value       = local.subnet_ids
}

output "vpc_id" {
  description = "ID of the VPC containing the cluster"
  value       = local.vpc_id
}

# ----
# Credentials and users
# ----

output "master_secret_arn" {
  description = "ARN of the RDS-managed Secrets Manager secret holding the master credentials"
  value       = var.enabled ? aws_rds_cluster.main[0].master_user_secret[0].secret_arn : ""
}

output "app_user_connect_arns" {
  description = "Map of IAM-auth app user name to the rds-db:connect resource ARN to grant to its IAM role"
  value       = local.app_user_connect_arns
}

output "human_user_connect_arns" {
  description = "Map of human user name to the rds-db:connect resource ARN to grant to their IAM identity"
  value       = local.human_user_connect_arns
}

output "password_user_secret_arns" {
  description = "Map of password app user name to the ARN of its rotated Secrets Manager secret"
  value       = { for k, v in aws_secretsmanager_secret.password_user : k => v.arn }
}

# ----
# Encryption
# ----

output "kms_key_id" {
  description = "ID of the KMS key used for encryption"
  value       = var.enabled && var.encryption_config.create_kms_key ? aws_kms_key.main[0].key_id : ""
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for encryption"
  value       = local.kms_key_id
}

output "kms_alias_name" {
  description = "Name of the KMS key alias"
  value       = var.enabled && var.encryption_config.create_kms_key ? aws_kms_alias.main[0].name : ""
}

# ----
# Monitoring
# ----

output "alarm_topic_arn" {
  description = "ARN of the SNS topic receiving alarms and availability notifications. Empty when alarms are off."
  value       = local.alarm_sns_topic_arn
}

output "alarm_topic_name" {
  description = "Name of the SNS topic created by the module. Empty when a topic was supplied or alarms are off."
  value       = local.create_sns_topic ? aws_sns_topic.alarms[0].name : ""
}

# ----
# Pricing
# ----

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD for module resources"
  value       = module.pricing.monthly_cost_estimate
}

output "cost_breakdown" {
  description = "Detailed breakdown of monthly costs by service"
  value       = module.pricing.cost_breakdown
}

# ----
# Change data capture (FR-012). Null when cdc_config.mode is none; pipeline values are null in external mode.
# ----

output "cdc_mode" {
  description = "Active change data capture mode: none, external, dms or debezium"
  value       = var.cdc_config.mode
}

output "cdc_publication_name" {
  description = "Publication covering the captured tables"
  value       = local.cdc_enabled ? local.cdc_publication_name : null
}

output "cdc_replication_username" {
  description = "Database user with the rds_replication role. After a rotation the secret may hold its alternate, <name>_clone."
  value       = local.cdc_enabled ? local.cdc_username : null
}

output "cdc_replication_secret_arn" {
  description = "ARN of the rotated secret holding the replication user's credentials (username, password, host, port, dbname)"
  value       = local.cdc_enabled ? local.cdc_secret_arn : null
}

output "cdc_source_endpoint" {
  description = "Writer endpoint and port to replicate from. Logical replication only works against the writer."
  value       = local.cdc_enabled ? { host = aws_rds_cluster.main[0].endpoint, port = local.db_port, database = local.setup_database } : null
}

output "cdc_stream_arn" {
  description = "ARN of the Kinesis change stream (dms and debezium)"
  value       = local.cdc_pipeline_outputs["stream_arn"]
}

output "cdc_stream_name" {
  description = "Name of the Kinesis change stream (dms and debezium)"
  value       = local.cdc_pipeline_outputs["stream_name"]
}

output "cdc_table_namespace" {
  description = "Table bucket namespace of the raw change table (dms and debezium)"
  value       = local.cdc_pipeline_outputs["namespace"]
}

output "cdc_table_name" {
  description = "Name of the raw change table, created by the channel on first delivery (dms and debezium)"
  value       = local.cdc_pipeline_outputs["table_name"]
}

output "cdc_dlq_bucket_name" {
  description = "Bucket receiving change records the channel could not deliver (dms and debezium)"
  value       = local.cdc_pipeline_outputs["dlq_bucket_name"]
}

output "cdc_log_group_name" {
  description = "Log group of the pipeline: the Debezium task, or the delivery channel for dms (DMS task logs are in dms-tasks-<instance>)"
  value       = local.cdc_pipeline_outputs["log_group_name"]
}

output "cdc_pipeline_security_group_id" {
  description = "Security group of the pipeline (dms and debezium)"
  value       = local.cdc_pipeline == null ? null : local.cdc_pipeline_security_group_id
}

output "cdc_pipeline_id" {
  description = "DMS replication task ARN or ECS service ARN of the change producer"
  value       = local.cdc_pipeline_outputs["pipeline_id"]
}

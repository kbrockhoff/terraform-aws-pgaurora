output "security_group_id" {
  description = "Security group of the replication instance. Admit it on the cluster's database port."
  value       = var.enabled ? aws_security_group.pipeline[0].id : ""
}

output "replication_instance_arn" {
  description = "ARN of the DMS replication instance"
  value       = var.enabled ? aws_dms_replication_instance.this[0].replication_instance_arn : ""
}

output "replication_task_arn" {
  description = "ARN of the DMS replication task"
  value       = var.enabled ? aws_dms_replication_task.this[0].replication_task_arn : ""
}

output "pipeline_id" {
  description = "Identifier of the change producer (the replication task ARN)"
  value       = var.enabled ? aws_dms_replication_task.this[0].replication_task_arn : ""
}

output "stream_arn" {
  description = "ARN of the change stream"
  value       = module.delivery.stream_arn
}

output "stream_name" {
  description = "Name of the change stream"
  value       = module.delivery.stream_name
}

output "firehose_arn" {
  description = "ARN of the Data Firehose stream writing the raw table"
  value       = module.delivery.firehose_arn
}

output "transform_function_name" {
  description = "Lambda function that adds captured_at to each DMS record for Firehose"
  value       = module.delivery.transform_function_name
}

output "namespace" {
  description = "Table bucket namespace of the raw table"
  value       = module.delivery.namespace
}

output "table_name" {
  description = "Name of the raw streaming table"
  value       = module.delivery.table_name
}

output "dlq_bucket_name" {
  description = "Name of the dead-letter bucket for undeliverable records"
  value       = module.delivery.dlq_bucket_name
}

output "log_group_name" {
  description = "CloudWatch log group of the Firehose delivery. DMS task logs are in dms-tasks-<instance>."
  value       = module.delivery.log_group_name
}

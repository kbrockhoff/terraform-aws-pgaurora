output "security_group_id" {
  description = "Security group of the Debezium task. Admit it on the cluster's database port."
  value       = var.enabled ? aws_security_group.pipeline[0].id : ""
}

output "ecs_cluster_arn" {
  description = "ARN of the ECS cluster"
  value       = var.enabled ? aws_ecs_cluster.this[0].arn : ""
}

output "ecs_service_arn" {
  description = "ARN of the ECS service running Debezium Server"
  value       = var.enabled ? aws_ecs_service.this[0].id : ""
}

output "pipeline_id" {
  description = "Identifier of the change producer (the ECS service ARN)"
  value       = var.enabled ? aws_ecs_service.this[0].id : ""
}

output "task_definition_arn" {
  description = "ARN of the current task definition"
  value       = var.enabled ? aws_ecs_task_definition.this[0].arn : ""
}

output "slot_name" {
  description = "Name of the logical replication slot Debezium creates and reads"
  value       = var.enabled ? local.slot_name : ""
}

output "image_uri" {
  description = "Image the task runs, through the ECR pull-through cache"
  value       = var.enabled ? local.image_uri : ""
}

output "stream_arn" {
  description = "ARN of the change stream"
  value       = module.delivery.stream_arn
}

output "stream_name" {
  description = "Name of the change stream"
  value       = module.delivery.stream_name
}

output "channel_arn" {
  description = "ARN of the Kinesis channel writing the raw table"
  value       = module.delivery.channel_arn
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
  description = "CloudWatch log group of the Debezium task"
  value       = var.enabled ? aws_cloudwatch_log_group.this[0].name : ""
}

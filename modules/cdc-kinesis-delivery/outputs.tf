output "stream_arn" {
  description = "ARN of the change stream"
  value       = var.enabled ? aws_kinesis_stream.this[0].arn : ""
}

output "stream_name" {
  description = "Name of the change stream"
  value       = var.enabled ? aws_kinesis_stream.this[0].name : ""
}

output "channel_arn" {
  description = "ARN of the Kinesis channel delivering to S3 Tables"
  value       = var.enabled ? awscc_kinesis_channel.this[0].channel_arn : ""
}

output "channel_name" {
  description = "Name of the Kinesis channel"
  value       = var.enabled ? local.channel_name : ""
}

output "namespace" {
  description = "Table bucket namespace of the raw table"
  value       = var.enabled ? var.namespace : ""
}

output "table_name" {
  description = "Name of the raw streaming table"
  value       = var.enabled ? var.table_name : ""
}

output "dlq_bucket_name" {
  description = "Name of the dead-letter bucket"
  value       = var.enabled ? aws_s3_bucket.dlq[0].id : ""
}

output "dlq_bucket_arn" {
  description = "ARN of the dead-letter bucket"
  value       = var.enabled ? aws_s3_bucket.dlq[0].arn : ""
}

output "schema_arn" {
  description = "ARN of the Glue schema the channel validates records against"
  value       = var.enabled ? aws_glue_schema.this[0].arn : ""
}

output "log_group_name" {
  description = "CloudWatch log group of the channel"
  value       = var.enabled ? aws_cloudwatch_log_group.channel[0].name : ""
}

output "alarm_metric_dimensions" {
  description = "Dimensions of the AWS/Kinesis DeliveryToIceberg metrics for this channel"
  value = var.enabled ? {
    ChannelName = local.channel_name
    StreamName  = local.stream_name
  } : {}
}

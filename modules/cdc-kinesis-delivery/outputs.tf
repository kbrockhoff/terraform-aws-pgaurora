output "stream_arn" {
  description = "ARN of the change stream"
  value       = var.enabled ? aws_kinesis_stream.this[0].arn : ""
}

output "stream_name" {
  description = "Name of the change stream"
  value       = var.enabled ? aws_kinesis_stream.this[0].name : ""
}

output "delivery_method" {
  description = "How records reach the table: channel or firehose"
  value       = var.enabled ? var.delivery_method : ""
}

output "channel_arn" {
  description = "ARN of the Kinesis channel delivering to S3 Tables (channel method)"
  value       = local.use_channel ? awscc_kinesis_channel.this[0].channel_arn : ""
}

output "channel_name" {
  description = "Name of the Kinesis channel (channel method)"
  value       = local.use_channel ? local.channel_name : ""
}

output "firehose_arn" {
  description = "ARN of the Data Firehose stream delivering to S3 Tables (firehose method)"
  value       = local.use_firehose ? aws_kinesis_firehose_delivery_stream.this[0].arn : ""
}

output "transform_function_name" {
  description = "Lambda function that reshapes records for Firehose (firehose method)"
  value       = local.use_firehose ? aws_lambda_function.transform[0].function_name : ""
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
  description = "ARN of the Glue schema the channel validates records against (channel method)"
  value       = local.use_channel ? aws_glue_schema.this[0].arn : ""
}

output "log_group_name" {
  description = "CloudWatch log group of the channel or Firehose stream"
  value       = var.enabled ? aws_cloudwatch_log_group.channel[0].name : ""
}

output "alarm_metric_dimensions" {
  description = "Namespace and dimensions of the DeliveryToIceberg metrics: AWS/Kinesis per channel, or AWS/Firehose per delivery stream"
  value       = var.enabled ? local.delivery_metrics : null
}

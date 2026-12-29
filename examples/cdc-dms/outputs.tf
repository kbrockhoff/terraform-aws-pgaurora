output "writer_endpoint" {
  description = "Cluster (writer) endpoint"
  value       = module.main.writer_endpoint
}

output "cdc_stream_name" {
  description = "Kinesis stream carrying the change records"
  value       = module.main.cdc_stream_name
}

output "cdc_table" {
  description = "Raw change table, created on first delivery"
  value       = "${module.main.cdc_table_namespace}.${module.main.cdc_table_name}"
}

output "cdc_dlq_bucket_name" {
  description = "Bucket receiving records the channel could not deliver"
  value       = module.main.cdc_dlq_bucket_name
}

output "cdc_pipeline_id" {
  description = "Change producer: DMS task ARN or ECS service ARN"
  value       = module.main.cdc_pipeline_id
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD"
  value       = module.main.monthly_cost_estimate
}

output "cost_breakdown" {
  description = "Estimated monthly cost in USD by component"
  value       = module.main.cost_breakdown
}

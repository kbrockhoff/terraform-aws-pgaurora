# ----
# Outputs (modules.md section 1)
# ----

output "pipeline_role_arn" {
  description = "ARN of the GitHub Actions pipeline role, for configure-aws-credentials (null when pipeline_identity.create_role is false)"
  value       = try(aws_iam_role.pipeline[0].arn, null)
}

output "pipeline_policy_json" {
  description = "The pipeline permissions as a JSON policy document, for attaching to an existing role"
  value       = try(data.aws_iam_policy_document.pipeline[0].json, null)
}

output "config_parameter_name" {
  description = "Name of the SSM parameter holding the run configuration (the shared workflow's config-parameter input)"
  value       = try(aws_ssm_parameter.config[0].name, null)
}

output "artifact_bucket_name" {
  description = "Name of the bucket for bundles, run results and schema snapshots"
  value       = try(aws_s3_bucket.artifacts[0].bucket, null)
}

output "ecs_cluster_arn" {
  description = "ARN of the ECS cluster the runner tasks run in"
  value       = var.enabled ? local.ecs_cluster_arn : null
}

output "task_definition_family" {
  description = "Family of the runner task definition"
  value       = try(aws_ecs_task_definition.this[0].family, null)
}

output "task_definition_arn" {
  description = "ARN of the current runner task definition revision"
  value       = try(aws_ecs_task_definition.this[0].arn, null)
}

output "security_group_id" {
  description = "ID of the runner security group"
  value       = try(aws_security_group.runner[0].id, null)
}

output "log_group_name" {
  description = "Name of the run log group (/aws/rds/cluster/<cluster id>/schema-migrations/<instance>)"
  value       = try(aws_cloudwatch_log_group.this[0].name, null)
}

output "image_uri" {
  description = "The runner image the task runs, pinned by digest"
  value       = var.enabled ? local.image_uri : null
}

output "monthly_cost_estimate" {
  description = "Estimated monthly cost in USD of this instance, from cost_assumptions"
  value       = module.cost_estimation.monthly_cost_estimate
}

output "cost_breakdown" {
  description = "Estimated monthly cost by service"
  value       = module.cost_estimation.cost_breakdown
}

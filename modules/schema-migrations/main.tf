# ----
# ECS cluster, run log group and the pipeline configuration parameter (FR-011, FR-025, FR-026)
# ----

resource "aws_ecs_cluster" "this" {
  #checkov:skip=CKV_AWS_65:Runs last minutes and report through their logs and results; Container Insights would cost more than the runs
  count = var.enabled && var.runner.ecs_cluster_arn == null ? 1 : 0

  name = local.base_name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }

  tags = merge(local.tags, {
    Name = local.base_name
  })
}

# Under /aws/rds/cluster/<cluster id>/ so the cluster key's policy already lets CloudWatch Logs use it
resource "aws_cloudwatch_log_group" "this" {
  #checkov:skip=CKV_AWS_338:Retention follows the environment type (365 days with retention.extended in Enhanced types)
  count = var.enabled ? 1 : 0

  name              = local.log_group_name
  retention_in_days = local.log_days
  kms_key_id        = var.kms_key_arn

  tags = merge(local.tags, {
    Name = local.log_group_name
  })
}

# Everything the shared workflow needs to start a run. Not secret: names, IDs and flags only.
resource "aws_ssm_parameter" "config" {
  #checkov:skip=CKV2_AWS_34:Holds no secret (resource names and flags); a String lets the pipeline read it without KMS
  count = var.enabled ? 1 : 0

  name        = local.config_parameter_name
  description = "Schema migration run configuration for ${var.name_prefix} (${var.instance_name})"
  type        = "String"
  value = jsonencode({
    schema_version    = 1
    cluster_arn       = local.ecs_cluster_arn
    task_family       = aws_ecs_task_definition.this[0].family
    container_name    = local.container_name
    subnet_ids        = var.network.subnet_ids
    security_group_id = aws_security_group.runner[0].id
    bucket            = aws_s3_bucket.artifacts[0].bucket
    log_group         = aws_cloudwatch_log_group.this[0].name
    log_stream_prefix = "run/${local.container_name}"
    region            = local.region
    instance          = var.instance_name
    validate_allowed  = local.allow_validate
    run_timeout       = local.run_timeout
  })

  tags = local.tags
}

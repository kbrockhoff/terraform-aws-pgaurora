data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region
  dns_suffix = data.aws_partition.current.dns_suffix

  # Defaults per environment type (specs/003-schema-migrations/architecture.md section 7). None uses the
  # Development values.
  baseline_defaults = {
    lock_timeout   = "30s", statement_timeout = "15min", queue_timeout = "10min", run_timeout = "60min",
    allow_validate = true, destructive_gate = false, log_days = 7, bundle_days = 90, force_destroy = true,
    alarms         = false, enhanced = false
  }
  enhanced_defaults = {
    lock_timeout   = "5s", statement_timeout = "15min", queue_timeout = "10min", run_timeout = "60min",
    allow_validate = true, destructive_gate = true, log_days = 90, bundle_days = 400, force_destroy = false,
    alarms         = false, enhanced = true
  }
  environment_defaults = {
    None            = local.baseline_defaults
    Ephemeral       = local.baseline_defaults
    Development     = local.baseline_defaults
    Testing         = local.baseline_defaults
    UAT             = local.enhanced_defaults
    Production      = merge(local.enhanced_defaults, { allow_validate = false, alarms = true })
    MissionCritical = merge(local.enhanced_defaults, { allow_validate = false, alarms = true })
  }
  env = local.environment_defaults[var.environment_type]

  # Resolved settings
  lock_timeout      = coalesce(var.execution.lock_timeout, local.env.lock_timeout)
  statement_timeout = coalesce(var.execution.statement_timeout, local.env.statement_timeout)
  queue_timeout     = coalesce(var.execution.queue_timeout, local.env.queue_timeout)
  run_timeout       = coalesce(var.execution.run_timeout, local.env.run_timeout)
  allow_validate    = coalesce(var.execution.allow_validate, local.env.allow_validate)
  destructive_gate  = coalesce(var.execution.destructive_gate, local.env.destructive_gate)
  log_days          = coalesce(var.retention.log_days, local.env.enhanced && var.retention.extended ? 365 : local.env.log_days)
  bundle_days       = coalesce(var.retention.bundle_days, local.env.bundle_days)
  force_destroy     = coalesce(var.artifact_bucket.force_destroy, local.env.force_destroy)
  alarms_enabled    = var.enabled && coalesce(var.alarms.enabled, local.env.alarms)

  # Durations in seconds, for the preconditions and the session check
  duration_units = { ms = 0.001, s = 1, min = 60, h = 3600 }
  duration_seconds = {
    for k, d in {
      lock      = local.lock_timeout
      statement = local.statement_timeout
      queue     = local.queue_timeout
      run       = local.run_timeout
    } : k => tonumber(regex("^[0-9]+", d)) * local.duration_units[regex("[a-z]+$", d)]
  }

  # Names
  base_name             = "${var.name_prefix}-${var.instance_name}-migrate"
  log_group_name        = "/aws/rds/cluster/${var.database.cluster_id}/schema-migrations/${var.instance_name}"
  config_parameter_name = "/${var.name_prefix}/schema-migrations/${var.instance_name}"
  # Account-regional bucket name; a long base name is cut and given a short hash to stay within 63
  bucket_suffix    = "-${local.account_id}-${local.region}"
  bucket_full_name = "${local.base_name}${local.bucket_suffix}"
  bucket_room      = 63 - length(local.bucket_suffix)
  bucket_default_name = length(local.bucket_full_name) <= 63 ? local.bucket_full_name : join("", [
    trimsuffix(substr(local.base_name, 0, local.bucket_room - 7), "-"),
    "-", substr(md5(local.bucket_full_name), 0, 6), local.bucket_suffix,
  ])
  bucket_name = coalesce(var.artifact_bucket.name, local.bucket_default_name)
  # ECR pull-through cache prefixes are at most 30 characters
  repository_prefix = coalesce(var.runner.repository_prefix, trimsuffix(substr("${var.name_prefix}-mig-${var.instance_name}", 0, 30), "-"))
  container_name    = "migrate"

  # Runner image published by this repository to ECR Public. runner-image.yml updates the digest on the
  # release-please branch, so each release pins its own image. The all-zero digest is a placeholder
  # until the bootstrap image is published (tasks.md T009).
  image_registry_alias = "kbrockhoff"
  image_repository     = "pgaurora-migrator"
  image_digest         = "sha256:0000000000000000000000000000000000000000000000000000000000000000"
  cached_image         = "${local.account_id}.dkr.ecr.${local.region}.${local.dns_suffix}/${local.repository_prefix}/${local.image_registry_alias}/${local.image_repository}@${local.image_digest}"
  image_uri            = coalesce(var.runner.image_uri, local.cached_image)
  use_pull_through     = var.runner.image_uri == null

  ecs_cluster_arn = var.runner.ecs_cluster_arn != null ? var.runner.ecs_cluster_arn : try(aws_ecs_cluster.this[0].arn, null)

  # HTTPS egress: listed destinations, or open when none are listed
  api_egress_open = length(var.network.api_egress.prefix_list_ids) + length(var.network.api_egress.cidr_blocks) == 0

  tags = merge(var.tags, {
    ModuleName    = "kbrockhoff/pgaurora/aws//modules/schema-migrations"
    ModuleEnvType = var.environment_type
  })
  data_tags = merge(local.tags, var.data_tags)
}

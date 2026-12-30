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
  # The cut form is <name_prefix>-mig-<hash of the full name><suffix>: unique per instance, and
  # modules/deployer scopes bucket grants to "<name_prefix>-*-migrate-*" and "<name_prefix>-mig-*".
  # The hash has 6 to 16 characters (6 for a 24-character prefix in the longest region names).
  bucket_hash_length = min(16, local.bucket_room - length(var.name_prefix) - 5)
  bucket_default_name = length(local.bucket_full_name) <= 63 ? local.bucket_full_name : join("", [
    "${var.name_prefix}-mig-", substr(md5(local.bucket_full_name), 0, local.bucket_hash_length), local.bucket_suffix,
  ])
  bucket_name = coalesce(var.artifact_bucket.name, local.bucket_default_name)
  # ECR pull-through cache prefixes are at most 30 characters; a longer default is cut and given a hash
  repository_full_prefix = "${var.name_prefix}-mig-${var.instance_name}"
  # of the whole name, so two instances never share a prefix. Both forms start with "<name_prefix>-"
  # (modules/deployer scopes repository grants to it).
  repository_hash = md5(local.repository_full_prefix)
  repository_cut_prefix = length(var.name_prefix) <= 22 ? join("-", [
    trimsuffix(substr(local.repository_full_prefix, 0, 23), "-"), substr(local.repository_hash, 0, 6),
  ]) : "${var.name_prefix}-${substr(local.repository_hash, 0, 29 - length(var.name_prefix))}"
  repository_prefix = coalesce(var.runner.repository_prefix,
  length(local.repository_full_prefix) <= 30 ? local.repository_full_prefix : local.repository_cut_prefix)
  container_name = "migrate"

  # Runner image published by this repository to ECR Public. runner-image.yml updates the digest on the
  # release-please branch, so each release pins its own image. The all-zero digest is a placeholder
  # until the bootstrap image is published (tasks.md T009).
  image_registry_alias = "kbrockhoff"
  image_repository     = "pgaurora-migrator"
  image_digest         = "sha256:01809361194530742828af688c6019b58f39480bda8012b2d48888373f6605d0"
  cached_image         = "${local.account_id}.dkr.ecr.${local.region}.${local.dns_suffix}/${local.repository_prefix}/${local.image_registry_alias}/${local.image_repository}@${local.image_digest}"
  image_uri            = coalesce(var.runner.image_uri, local.cached_image)
  use_pull_through     = var.runner.image_uri == null
  # A private ECR mirror given in runner.image_uri: its repository gets the pull grant
  # (<account>.dkr.ecr.<region>.<dns suffix>/<repository>@sha256:...)
  mirror_ecr = var.runner.image_uri == null ? null : try(regex(
    "^(?P<account>[0-9]{12})\\.dkr\\.ecr(?:-fips)?\\.(?P<region>[a-z0-9-]+)\\.[a-z0-9.]+/(?P<repository>[^@:]+)(?::[^@]+)?@sha256:",
  var.runner.image_uri), null)
  mirror_repository_arn = local.mirror_ecr == null ? null : "arn:${local.partition}:ecr:${local.mirror_ecr.region}:${local.mirror_ecr.account}:repository/${local.mirror_ecr.repository}"
  # Tag on every task this instance starts (RunTask --propagate-tags TASK_DEFINITION); the pipeline role
  # may stop only tasks that carry it
  instance_tag_key   = "pgaurora:schema-migrations"
  instance_tag_value = local.base_name

  ecs_cluster_arn = var.runner.ecs_cluster_arn != null ? var.runner.ecs_cluster_arn : try(aws_ecs_cluster.this[0].arn, null)

  # HTTPS egress: listed destinations, or open when none are listed
  api_egress_open = length(var.network.api_egress.prefix_list_ids) + length(var.network.api_egress.cidr_blocks) == 0

  tags = merge(var.tags, {
    ModuleName    = "kbrockhoff/pgaurora/aws//modules/schema-migrations"
    ModuleEnvType = var.environment_type
  })
  data_tags = merge(local.tags, var.data_tags)
}

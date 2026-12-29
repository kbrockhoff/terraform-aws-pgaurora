locals {
  # ----
  # Environment type defaults (plan.md, Environment Configuration)
  # ----

  environment_defaults = {
    # None: every value comes from the config objects; these are the fallbacks when they are null
    None = {
      tier                         = "custom"
      compute_model                = "serverless"
      min_capacity_baseline        = false
      seconds_until_auto_pause     = 1800
      reader_count                 = 0
      backup_retention_days        = 7
      deletion_protection          = true
      keep_final_snapshot          = false
      apply_immediately            = false
      log_retention_days           = 30
      monitoring_enabled           = false
      monitoring_interval          = 60
      alarms_enabled               = false
      kms_key_deletion_window_days = var.encryption_config.kms_key_deletion_window_days
      secret_recovery_window_days  = 30
      rpo_hours                    = null
      rto_hours                    = null
    }
    Ephemeral = {
      tier                         = "baseline"
      compute_model                = "serverless"
      min_capacity_baseline        = true
      seconds_until_auto_pause     = 300
      reader_count                 = 0
      backup_retention_days        = 1 # Aurora minimum
      deletion_protection          = false
      keep_final_snapshot          = false
      apply_immediately            = true
      log_retention_days           = 7
      monitoring_enabled           = false
      monitoring_interval          = 60
      alarms_enabled               = false
      kms_key_deletion_window_days = 7
      secret_recovery_window_days  = 7
      rpo_hours                    = null
      rto_hours                    = 48
    }
    Development = {
      tier                         = "baseline"
      compute_model                = "serverless"
      min_capacity_baseline        = true
      seconds_until_auto_pause     = 1800
      reader_count                 = 0
      backup_retention_days        = 7
      deletion_protection          = false
      keep_final_snapshot          = false
      apply_immediately            = true
      log_retention_days           = 7
      monitoring_enabled           = false
      monitoring_interval          = 60
      alarms_enabled               = false
      kms_key_deletion_window_days = 7
      secret_recovery_window_days  = 7
      rpo_hours                    = 24
      rto_hours                    = 48
    }
    Testing = {
      tier                         = "baseline"
      compute_model                = "serverless"
      min_capacity_baseline        = true
      seconds_until_auto_pause     = 1800
      reader_count                 = 0
      backup_retention_days        = 7
      deletion_protection          = false
      keep_final_snapshot          = false
      apply_immediately            = true
      log_retention_days           = 7
      monitoring_enabled           = false
      monitoring_interval          = 60
      alarms_enabled               = false
      kms_key_deletion_window_days = 14
      secret_recovery_window_days  = 7
      rpo_hours                    = 24
      rto_hours                    = 48
    }
    UAT = {
      tier                         = "uat"
      compute_model                = "provisioned"
      min_capacity_baseline        = false
      seconds_until_auto_pause     = 1800
      reader_count                 = 1
      backup_retention_days        = 14
      deletion_protection          = true
      keep_final_snapshot          = false
      apply_immediately            = false
      log_retention_days           = 30
      monitoring_enabled           = false # Opt-in for UAT (principles v1.1.0, Principle IV)
      monitoring_interval          = 60
      alarms_enabled               = false # Opt-in for UAT (principles v1.1.0, Principle IV)
      kms_key_deletion_window_days = 14
      secret_recovery_window_days  = 30
      rpo_hours                    = 12
      rto_hours                    = 24
    }
    Production = {
      tier                         = "production"
      compute_model                = "provisioned"
      min_capacity_baseline        = false
      seconds_until_auto_pause     = 1800
      reader_count                 = 1
      backup_retention_days        = 30
      deletion_protection          = true
      keep_final_snapshot          = true
      apply_immediately            = false
      log_retention_days           = 90
      monitoring_enabled           = true
      monitoring_interval          = 60
      alarms_enabled               = true
      kms_key_deletion_window_days = 30
      secret_recovery_window_days  = 30
      rpo_hours                    = 1
      rto_hours                    = 4
    }
    MissionCritical = {
      tier                         = "production"
      compute_model                = "provisioned"
      min_capacity_baseline        = false
      seconds_until_auto_pause     = 1800
      reader_count                 = 2
      backup_retention_days        = 35
      deletion_protection          = true
      keep_final_snapshot          = true
      apply_immediately            = false
      log_retention_days           = 90
      monitoring_enabled           = true
      monitoring_interval          = 15
      alarms_enabled               = true
      kms_key_deletion_window_days = 30
      secret_recovery_window_days  = 30
      rpo_hours                    = 0.083 # 5 minutes
      rto_hours                    = 1
    }
  }

  env = local.environment_defaults[var.environment_type]

  # CDC defaults per environment type (specs/002-cdc-streaming/plan.md, Environment Configuration).
  # dms_class_family is completed with the size category in cdc.tf.
  cdc_environment_defaults = {
    None            = { wal_keep_size_gb = 50, stream_retention_hours = 24, dms_class_family = "c6i", dms_multi_az = false, debezium_cpu = 1024, debezium_memory = 2048, container_insights = false }
    Ephemeral       = { wal_keep_size_gb = 10, stream_retention_hours = 24, dms_class_family = "t3", dms_multi_az = false, debezium_cpu = 512, debezium_memory = 1024, container_insights = false }
    Development     = { wal_keep_size_gb = 10, stream_retention_hours = 24, dms_class_family = "t3", dms_multi_az = false, debezium_cpu = 512, debezium_memory = 1024, container_insights = false }
    Testing         = { wal_keep_size_gb = 10, stream_retention_hours = 24, dms_class_family = "t3", dms_multi_az = false, debezium_cpu = 512, debezium_memory = 1024, container_insights = false }
    UAT             = { wal_keep_size_gb = 50, stream_retention_hours = 168, dms_class_family = "c6i", dms_multi_az = false, debezium_cpu = 1024, debezium_memory = 2048, container_insights = false }
    Production      = { wal_keep_size_gb = 200, stream_retention_hours = 168, dms_class_family = "r6i", dms_multi_az = true, debezium_cpu = 1024, debezium_memory = 2048, container_insights = true }
    MissionCritical = { wal_keep_size_gb = 200, stream_retention_hours = 168, dms_class_family = "r6i", dms_multi_az = true, debezium_cpu = 2048, debezium_memory = 4096, container_insights = true }
  }

  cdc_env = local.cdc_environment_defaults[var.environment_type]

  # ----
  # Size categories (plan.md, Compute Resources)
  # ----

  serverless_capacity = {
    "8G"   = { enhanced_min = 0.5, max = 2 }
    "32G"  = { enhanced_min = 2, max = 8 }
    "128G" = { enhanced_min = 4, max = 16 }
    "256G" = { enhanced_min = 8, max = 32 }
  }

  # Preferred classes in order; the first one orderable for the engine and region is used
  provisioned_classes = {
    uat = {
      "8G"   = ["db.t4g.medium", "db.t3.medium"]
      "32G"  = ["db.r8g.large", "db.r7g.large"]
      "128G" = ["db.r8g.xlarge", "db.r7g.xlarge"]
      "256G" = ["db.r8g.2xlarge", "db.r7g.2xlarge"]
    }
    # Production, MissionCritical and None never default to burstable classes
    other = {
      "8G"   = ["db.r8g.large", "db.r7g.large"]
      "32G"  = ["db.r8g.large", "db.r7g.large"]
      "128G" = ["db.r8g.xlarge", "db.r7g.xlarge"]
      "256G" = ["db.r8g.2xlarge", "db.r7g.2xlarge"]
    }
  }

  size_category = var.cluster_config.size_category

  # ----
  # Effective settings: explicit config first, environment default otherwise
  # ----

  effective_compute_model = coalesce(var.cluster_config.compute_model, local.env.compute_model)
  is_serverless           = local.effective_compute_model == "serverless"

  effective_min_capacity = coalesce(
    var.cluster_config.min_capacity,
    local.env.min_capacity_baseline ? 0 : local.serverless_capacity[local.size_category].enhanced_min,
  )
  effective_max_capacity = coalesce(var.cluster_config.max_capacity, local.serverless_capacity[local.size_category].max)
  # Auto-pause can only be set when the minimum capacity is 0
  effective_seconds_until_auto_pause = local.effective_min_capacity == 0 ? local.env.seconds_until_auto_pause : null

  preferred_instance_classes = local.env.tier == "uat" ? (
    local.provisioned_classes.uat[local.size_category]
  ) : local.provisioned_classes.other[local.size_category]

  effective_reader_count        = coalesce(var.cluster_config.reader_count, local.env.reader_count)
  instance_count                = 1 + local.effective_reader_count
  effective_backup_retention    = coalesce(var.compliance_config.backup_retention_days, local.env.backup_retention_days)
  effective_deletion_protection = coalesce(var.cluster_config.deletion_protection, local.env.deletion_protection)
  effective_keep_final_snapshot = coalesce(var.keep_final_snapshot, local.env.keep_final_snapshot)
  effective_skip_final_snapshot = !local.effective_keep_final_snapshot
  effective_apply_immediately   = coalesce(var.cluster_config.apply_immediately, local.env.apply_immediately)
  effective_log_retention_days  = coalesce(var.compliance_config.log_retention_days, local.env.log_retention_days)
  effective_monitoring_enabled  = coalesce(var.monitoring_config.enabled, local.env.monitoring_enabled)
  effective_monitoring_interval = local.effective_monitoring_enabled ? coalesce(var.monitoring_config.interval_seconds, local.env.monitoring_interval) : 0
  effective_alarms_enabled      = coalesce(var.alarms_config.enabled, local.env.alarms_enabled)

  is_snapshot_restore = var.cluster_config.snapshot_identifier != null

  # ----
  # Extensions (FR-016a)
  # ----

  # Allowlist: supported majors and any library that must be preloaded at startup
  extension_allowlist = {
    "vector"             = { majors = [15, 16, 17], preload = null }
    "postgis"            = { majors = [15, 16, 17], preload = null }
    "postgis_topology"   = { majors = [15, 16, 17], preload = null }
    "postgis_raster"     = { majors = [15, 16, 17], preload = null }
    "fuzzystrmatch"      = { majors = [15, 16, 17], preload = null }
    "pg_stat_statements" = { majors = [15, 16, 17], preload = "pg_stat_statements" }
    "pg_trgm"            = { majors = [15, 16, 17], preload = null }
    "pgcrypto"           = { majors = [15, 16, 17], preload = null }
    "uuid-ossp"          = { majors = [15, 16, 17], preload = null }
    "citext"             = { majors = [15, 16, 17], preload = null }
    "hstore"             = { majors = [15, 16, 17], preload = null }
    "btree_gin"          = { majors = [15, 16, 17], preload = null }
    "btree_gist"         = { majors = [15, 16, 17], preload = null }
    "tablefunc"          = { majors = [15, 16, 17], preload = null }
    "pgaudit"            = { majors = [15, 16, 17], preload = "pgaudit" }
    "pg_cron"            = { majors = [15, 16, 17], preload = "pg_cron" }
    "pg_partman"         = { majors = [15, 16, 17], preload = null }
  }

  extension_aliases = {
    "pgvector" = "vector"
  }

  requested_extensions = [
    for e in var.extensions : {
      name    = lookup(local.extension_aliases, e.name, e.name)
      schema  = e.schema
      version = e.version
    }
  ]

  # pgAudit is installed automatically when audit logging is enabled
  all_extensions = concat(
    local.requested_extensions,
    var.compliance_config.audit_logging_enabled && !contains([for e in local.requested_extensions : e.name], "pgaudit") ? [
      { name = "pgaudit", schema = null, version = null }
    ] : [],
  )

  unknown_extensions = [for e in local.all_extensions : e.name if !contains(keys(local.extension_allowlist), e.name)]

  # pg_stat_statements is always preloaded to keep the Aurora default
  shared_preload_libraries = join(",", distinct(concat(
    ["pg_stat_statements"],
    compact([for e in local.all_extensions : try(local.extension_allowlist[e.name].preload, null)]),
  )))

  has_pg_cron = contains([for e in local.all_extensions : e.name], "pg_cron")

  # ----
  # Users (FR-019, FR-020)
  # ----

  # Consumer app users plus the internal CDC replication user (cdc.tf), which is a password user
  app_users          = merge(var.users_config.app_users, local.cdc_app_users)
  password_users     = { for k, v in local.app_users : k => v if v.auth == "password" }
  iam_app_users      = { for k, v in local.app_users : k => v if v.auth == "iam" }
  has_password_users = length(local.password_users) > 0

  # Every IAM-login user (app and human) with effective access and schemas
  iam_users = merge(
    { for k, v in local.iam_app_users : k => { access = v.access, schemas = v.schemas, kind = "app" } },
    { for k, v in var.users_config.human_users : k => { access = v.access, schemas = v.schemas, kind = "human" } },
  )

  # Setup is requested when anything must run inside the database (FR-017)
  setup_requested = var.enabled && (
    length(local.app_users) > 0 ||
    length(var.users_config.human_users) > 0 ||
    length(local.all_extensions) > 0 ||
    length(var.setup_config.additional_sql_statements) > 0
  )
  data_api_enabled = local.setup_requested || var.setup_config.data_api_enabled

  # ----
  # AWS account, partition, and region info
  # ----

  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region
  dns_suffix = data.aws_partition.current.dns_suffix

  # ----
  # Naming and tagging
  # ----

  name_prefix        = var.name_prefix
  cluster_identifier = var.name_prefix
  db_port            = 5432

  # Common tags for all resources including module metadata
  common_tags = merge(var.tags, {
    ModuleName    = "kbrockhoff/pgaurora/aws"
    ModuleVersion = local.module_version
    ModuleEnvType = var.environment_type
  })
  # Data tags take precedence over common tags
  common_data_tags = merge(local.common_tags, var.data_tags)

  # ----
  # Encryption and notifications
  # ----

  # KMS key ARN - use provided key or the one created by the module
  kms_key_id = var.enabled ? (
    var.encryption_config.create_kms_key ? aws_kms_key.main[0].arn : var.encryption_config.kms_key_id
  ) : ""

  # SNS topic logic - use provided topic ARN or create new one
  create_sns_topic = var.enabled && local.effective_alarms_enabled && var.alarms_config.create_sns_topic
  alarm_sns_topic_arn = var.enabled && local.effective_alarms_enabled ? (
    var.alarms_config.create_sns_topic ? aws_sns_topic.alarms[0].arn : var.alarms_config.sns_topic_arn
  ) : ""
}

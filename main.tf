# ----
# Aurora PostgreSQL cluster
# ----

locals {
  # Database the initial SQL setup connects to. When restoring a snapshot, database_name is not
  # created, but still names the restored database to run setup in.
  setup_database = coalesce(var.cluster_config.database_name, "postgres")

  # The timestamp is ignored after creation, so it never causes drift
  final_snapshot_identifier = "${local.cluster_identifier}-final-${formatdate("YYYYMMDDhhmmss", timestamp())}"

  # Instance keys "01", "02", ... with Availability Zones assigned round-robin
  instances = var.enabled ? {
    for i in range(local.instance_count) : format("%02d", i + 1) => {
      availability_zone = length(local.availability_zones) > 0 ? local.availability_zones[i % length(local.availability_zones)] : null
      promotion_tier    = i == 0 ? 0 : 1
    }
  } : {}
}

resource "aws_rds_cluster" "main" {
  #checkov:skip=CKV2_AWS_8:Aurora continuous backups and retention are managed natively; an AWS Backup plan is a consumer-level choice
  #checkov:skip=CKV2_AWS_27:Statement logging is opt-in (compliance_config.audit_logging_enabled for pgAudit, or cluster_parameters) because it carries cost and may log sensitive data
  count = var.enabled ? 1 : 0

  cluster_identifier = local.cluster_identifier
  engine             = "aurora-postgresql"
  engine_mode        = "provisioned" # Serverless v2 runs db.serverless instances in a provisioned cluster
  engine_version     = local.engine_version
  port               = local.db_port

  # Snapshot restore (FR-007): the snapshot's databases and master username are kept
  snapshot_identifier = var.cluster_config.snapshot_identifier
  database_name       = local.is_snapshot_restore ? null : var.cluster_config.database_name
  master_username     = local.is_snapshot_restore ? null : "postgres"

  # Credentials (FR-013): RDS generates, stores and rotates the master password
  manage_master_user_password         = true
  master_user_secret_kms_key_id       = local.kms_key_id
  iam_database_authentication_enabled = true

  # Network (FR-014, FR-015)
  db_subnet_group_name   = aws_db_subnet_group.main[0].name
  vpc_security_group_ids = [aws_security_group.cluster[0].id]

  # Storage and encryption (FR-003a, FR-012)
  storage_encrypted = true
  kms_key_id        = local.kms_key_id
  storage_type      = var.cluster_config.io_optimized ? "aurora-iopt1" : ""

  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.main[0].name

  # Data API for initial SQL setup (FR-016, FR-017)
  enable_http_endpoint = local.data_api_enabled

  dynamic "serverlessv2_scaling_configuration" {
    for_each = local.is_serverless ? [1] : []
    content {
      min_capacity             = local.effective_min_capacity
      max_capacity             = local.effective_max_capacity
      seconds_until_auto_pause = local.effective_seconds_until_auto_pause
    }
  }

  # Backups and lifecycle (FR-009, FR-010, FR-011)
  backup_retention_period      = local.effective_backup_retention
  preferred_backup_window      = var.cluster_config.preferred_backup_window
  preferred_maintenance_window = var.cluster_config.preferred_maintenance_window
  deletion_protection          = local.effective_deletion_protection
  skip_final_snapshot          = local.effective_skip_final_snapshot
  # Always set, because it is ignored after creation: skip_final_snapshot can be turned off later
  final_snapshot_identifier   = local.final_snapshot_identifier
  copy_tags_to_snapshot       = true
  apply_immediately           = local.effective_apply_immediately
  allow_major_version_upgrade = var.cluster_config.allow_major_version_upgrade

  enabled_cloudwatch_logs_exports = ["postgresql"]

  tags = merge(local.common_data_tags, {
    Name = local.cluster_identifier
  })

  depends_on = [
    aws_cloudwatch_log_group.postgresql,
  ]

  lifecycle {
    # Changing the snapshot input must not replace a restored cluster; use terraform apply -replace
    ignore_changes = [
      snapshot_identifier,
      final_snapshot_identifier,
    ]

    precondition {
      condition     = !local.is_snapshot_restore || local.snapshot_engine == "aurora-postgresql"
      error_message = "The snapshot is not an Aurora PostgreSQL cluster snapshot."
    }
    precondition {
      condition     = !local.is_snapshot_restore || contains([15, 16, 17], local.snapshot_major_version)
      error_message = "The snapshot is from an unsupported PostgreSQL major version. Upgrade it to 15, 16 or 17 first; see the README section \"Restoring snapshots from older major versions\"."
    }
    precondition {
      condition     = !local.is_snapshot_restore || local.snapshot_major_version == 0 || local.snapshot_major_version == local.engine_major_version
      error_message = "cluster_config.engine_version must have the same major version as the snapshot being restored."
    }
    precondition {
      condition     = length(local.unknown_extensions) == 0
      error_message = "Unsupported extensions: ${join(", ", local.unknown_extensions)}. See the README for the extension allowlist."
    }
    precondition {
      condition = alltrue([
        for e in local.all_extensions : contains(try(local.extension_allowlist[e.name].majors, []), local.engine_major_version)
      ])
      error_message = "One or more extensions are not available for PostgreSQL ${local.engine_major_version}. See the README for the extension allowlist."
    }
  }
}

resource "aws_rds_cluster_instance" "main" {
  for_each = local.instances

  identifier         = "${local.cluster_identifier}-${each.key}"
  cluster_identifier = aws_rds_cluster.main[0].id
  engine             = aws_rds_cluster.main[0].engine
  engine_version     = aws_rds_cluster.main[0].engine_version
  instance_class     = local.instance_class

  db_subnet_group_name    = aws_db_subnet_group.main[0].name
  db_parameter_group_name = aws_db_parameter_group.main[0].name
  availability_zone       = each.value.availability_zone
  promotion_tier          = each.value.promotion_tier
  publicly_accessible     = false

  # Enhanced Monitoring and Performance Insights (FR-023)
  monitoring_interval                   = local.effective_monitoring_interval
  monitoring_role_arn                   = local.effective_monitoring_interval > 0 ? aws_iam_role.monitoring[0].arn : null
  performance_insights_enabled          = local.effective_monitoring_enabled
  performance_insights_kms_key_id       = local.effective_monitoring_enabled ? local.kms_key_id : null
  performance_insights_retention_period = local.effective_monitoring_enabled ? 7 : null

  auto_minor_version_upgrade = true
  apply_immediately          = local.effective_apply_immediately
  copy_tags_to_snapshot      = true

  tags = merge(local.common_data_tags, {
    Name = "${local.cluster_identifier}-${each.key}"
  })
}

# ----
# Optional schedule for the RDS-managed master secret (FR-013). Managed rotation: no Lambda.
# ----

resource "aws_secretsmanager_secret_rotation" "master" {
  #checkov:skip=CKV_AWS_304:The schedule comes from cluster_config.master_password_rotation_days; RDS rotates the master secret every 7 days by default
  count = var.enabled && var.cluster_config.master_password_rotation_days != null ? 1 : 0

  secret_id = aws_rds_cluster.main[0].master_user_secret[0].secret_arn

  rotation_rules {
    automatically_after_days = var.cluster_config.master_password_rotation_days
  }
}

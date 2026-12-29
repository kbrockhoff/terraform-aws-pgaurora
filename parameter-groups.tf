# ----
# Parameter groups (FR-004, FR-016a, FR-024)
# ----

locals {
  # Parameters the module always manages
  module_cluster_parameters = merge(
    {
      "shared_preload_libraries" = { value = local.shared_preload_libraries, apply_method = "pending-reboot" }
    },
    var.compliance_config.audit_logging_enabled ? {
      "pgaudit.log"  = { value = "ddl,role", apply_method = "immediate" }
      "pgaudit.role" = { value = "rds_pgaudit", apply_method = "immediate" }
    } : {},
    local.has_pg_cron ? {
      "cron.database_name" = { value = local.setup_database, apply_method = "pending-reboot" }
    } : {},
    # Change data capture (FR-005, FR-009). max_slot_wal_keep_size caps the WAL a stalled slot can hold.
    local.cdc_enabled ? {
      "max_replication_slots"  = { value = "10", apply_method = "pending-reboot" }
      "max_wal_senders"        = { value = "10", apply_method = "pending-reboot" }
      "max_slot_wal_keep_size" = { value = tostring(local.cdc_wal_keep_size_mb), apply_method = "immediate" }
      "wal_sender_timeout"     = { value = "0", apply_method = "immediate" }
    } : {},
  )

  # Consumer parameters layered on top; rds.force_ssl (and rds.logical_replication with CDC on) are
  # applied last so they can never be overridden
  cluster_parameters = merge(
    local.module_cluster_parameters,
    { for p in var.cluster_config.cluster_parameters : p.name => { value = p.value, apply_method = p.apply_method } },
    { "rds.force_ssl" = { value = "1", apply_method = "pending-reboot" } },
    local.cdc_enabled ? { "rds.logical_replication" = { value = "1", apply_method = "pending-reboot" } } : {},
  )

  instance_parameters = {
    for p in var.cluster_config.instance_parameters : p.name => { value = p.value, apply_method = p.apply_method }
  }
}

resource "aws_rds_cluster_parameter_group" "main" {
  count = var.enabled ? 1 : 0

  name_prefix = "${local.name_prefix}-"
  family      = local.parameter_group_family
  description = "Cluster parameters for ${local.cluster_identifier}"

  dynamic "parameter" {
    for_each = local.cluster_parameters
    content {
      name         = parameter.key
      value        = parameter.value.value
      apply_method = parameter.value.apply_method
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cluster"
  })

  lifecycle {
    create_before_destroy = true

    precondition {
      condition = local.cdc_pipeline == null || (
        try(local.cdc_table_bucket_parts[3], "") == local.region && try(local.cdc_table_bucket_parts[4], "") == local.account_id
      )
      error_message = "cdc_config.table_bucket_arn must be a table bucket in the same account and region as the cluster."
    }
  }
}

resource "aws_db_parameter_group" "main" {
  count = var.enabled ? 1 : 0

  name_prefix = "${local.name_prefix}-"
  family      = local.parameter_group_family
  description = "Instance parameters for ${local.cluster_identifier}"

  dynamic "parameter" {
    for_each = local.instance_parameters
    content {
      name         = parameter.key
      value        = parameter.value.value
      apply_method = parameter.value.apply_method
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-instance"
  })

  lifecycle {
    create_before_destroy = true
  }
}

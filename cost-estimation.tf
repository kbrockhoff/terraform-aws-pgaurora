# ----
# Pricing Calculator
# ----

locals {
  cost = var.cost_estimation_config

  # Serverless v2: average ACUs per instance and the hours they run. Instances pause only with a
  # minimum capacity of 0 and no RDS Proxy, which keeps a connection open to each instance.
  cost_serverless_average_acu  = coalesce(local.cost.serverless_average_acu, max(local.effective_min_capacity, 0.5))
  cost_serverless_can_pause    = local.effective_min_capacity == 0 && !local.cost.rds_proxy_enabled
  cost_serverless_active_hours = coalesce(local.cost.serverless_active_hours, local.cost_serverless_can_pause ? 160 : 730)

  # Backups beyond the free allowance (100% of cluster storage)
  cost_backup_storage_gb = local.cost.expected_storage_gb * local.cost.backup_daily_change_ratio * max(local.effective_backup_retention - 1, 0)

  # Alarm resources: per instance CPU or ACU, memory, local storage and connections, plus one
  # replica lag alarm when the cluster has readers
  cost_alarm_resource_count = local.effective_alarms_enabled ? (
    local.instance_count * 4 + (local.effective_reader_count > 0 ? 1 : 0)
  ) : 0
  # Billed alarm metrics: the connections anomaly detection alarm counts as 3 standard alarms
  cost_alarm_count = local.effective_alarms_enabled ? local.cost_alarm_resource_count + local.instance_count * 2 : 0

  # Rotation runs 4 Lambda steps per password user per rotation, about 2 seconds each at 128 MB
  cost_rotations_per_month = local.has_password_users ? length(local.password_users) * 30.4 / var.users_config.password_rotation_days : 0
  cost_lambda_requests     = local.cost_rotations_per_month * 4
}

module "pricing" {
  source = "./modules/cost-estimation"

  providers = {
    aws = aws.pricing
  }

  enabled = var.enabled && local.cost.enabled
  region  = local.region

  aurora_compute_model        = local.effective_compute_model
  aurora_io_optimized         = var.cluster_config.io_optimized
  aurora_instance_class       = local.is_serverless ? "db.r8g.large" : local.instance_class
  aurora_instance_hours       = var.enabled && !local.is_serverless ? local.instance_count * 730 : 0
  aurora_serverless_acu_hours = var.enabled && local.is_serverless ? local.instance_count * local.cost_serverless_average_acu * local.cost_serverless_active_hours : 0
  aurora_storage_gb           = var.enabled ? local.cost.expected_storage_gb : 0
  aurora_io_requests          = var.enabled ? local.cost.expected_io_requests_per_month : 0
  aurora_backup_storage_gb    = var.enabled ? local.cost_backup_storage_gb : 0
  rds_proxy_monthly_hours     = var.enabled && local.cost.rds_proxy_enabled ? 730 : 0

  # The RDS-managed master secret plus one secret per password user
  secretsmanager_secret_count = var.enabled ? 1 + length(local.password_users) : 0
  lambda_requests             = var.enabled ? local.cost_lambda_requests : 0
  lambda_duration_gb_seconds  = var.enabled ? local.cost_lambda_requests * 2 * 0.128 : 0

  kms_key_count               = var.enabled && var.encryption_config.create_kms_key ? 1 : 0
  cloudwatch_log_ingestion_gb = var.enabled ? local.cost.log_ingestion_gb : 0
  cloudwatch_alarm_count      = var.enabled ? local.cost_alarm_count : 0
  # Assumes each alarm resource notifies the module topic once per day
  sns_requests = local.create_sns_topic ? local.cost_alarm_resource_count * 30 : 0
}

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

  # ----
  # Change data capture
  # ----

  # Logical replication keeps the writer from pausing, and readers (promotion tier 1) pause only with
  # it, so every instance idles at 0.5 ACU for the hours it would otherwise be paused (FR-006)
  cost_cdc_writer_floor_acu_hours = local.cdc_enabled && local.is_serverless && local.cost_serverless_can_pause ? (
    max(730 - local.cost_serverless_active_hours, 0) * 0.5 * local.instance_count
  ) : 0

  # Change volume through the pipeline: one Kinesis ingest, one channel pass and one month of raw
  # table growth per month
  cost_cdc_change_gb_month = local.cdc_pipeline != null ? local.cost.cdc_change_gb_per_day * 30.4 : 0
  # Data held beyond the 24 hours of retention included in the on-demand stream price
  cost_cdc_extended_retention_gb_months = local.cdc_pipeline != null ? (
    local.cost.cdc_change_gb_per_day * max(min(local.cdc_stream_retention_hours, 168) - 24, 0) / 24
  ) : 0

  # Interface endpoints, one network interface per subnet: Secrets Manager and Kinesis for DMS,
  # plus CloudWatch Logs and the two ECR endpoints for Debezium
  cost_cdc_endpoint_count = local.cdc_pipeline != null && var.cdc_config.create_vpc_endpoints ? (
    local.cdc_pipeline == "dms" ? 2 : 5
  ) * length(local.subnet_ids) : 0

  # DMS replication instance storage: the submodule's environment default
  cost_cdc_dms_storage_gb = local.cdc_pipeline == "dms" ? (
    contains(["Production", "MissionCritical"], var.environment_type) ? 100 : 50
  ) : 0

  # CDC alarms: slot lag and transaction logs on the cluster; data freshness, failed rows and
  # dead-letter deliveries on the channel; source and target latency on the DMS task; running
  # tasks on the Debezium service where Container Insights is on
  cost_cdc_alarm_count = local.cdc_alarms_enabled ? 2 + (local.cdc_pipeline != null ? 3 : 0) + (
    local.cdc_pipeline == "dms" ? 2 : 0) + (
    local.cdc_pipeline == "debezium" && local.cdc_env.container_insights ? 1 : 0
  ) : 0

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
  # Priced as its own line (aurora_cdc_writer_floor)
  aurora_serverless_floor_acu_hours = local.cost_cdc_writer_floor_acu_hours
  aurora_io_requests                = var.enabled ? local.cost.expected_io_requests_per_month : 0
  aurora_backup_storage_gb          = var.enabled ? local.cost_backup_storage_gb : 0
  rds_proxy_monthly_hours           = var.enabled && local.cost.rds_proxy_enabled ? 730 : 0

  # The RDS-managed master secret plus one secret per password user
  secretsmanager_secret_count = var.enabled ? 1 + length(local.password_users) : 0
  lambda_requests             = var.enabled ? local.cost_lambda_requests : 0
  lambda_duration_gb_seconds  = var.enabled ? local.cost_lambda_requests * 2 * 0.128 : 0

  kms_key_count               = var.enabled && var.encryption_config.create_kms_key ? 1 : 0
  cloudwatch_log_ingestion_gb = var.enabled ? local.cost.log_ingestion_gb : 0
  cloudwatch_alarm_count      = var.enabled ? local.cost_alarm_count + local.cost_cdc_alarm_count : 0
  # Assumes each alarm resource notifies the module topic once per day
  sns_requests = local.create_sns_topic ? (local.cost_alarm_resource_count + local.cost_cdc_alarm_count) * 30 : 0

  # CDC pipelines (dms and debezium modes)
  dms_instance_class                   = local.cdc_dms_instance_class
  dms_multi_az                         = local.cdc_dms_multi_az
  dms_instance_hours                   = local.cdc_pipeline == "dms" ? 730 : 0
  dms_storage_gb                       = local.cost_cdc_dms_storage_gb
  kinesis_stream_hours                 = local.cdc_pipeline != null ? 730 : 0
  kinesis_ingest_gb                    = local.cost_cdc_change_gb_month
  kinesis_extended_retention_gb_months = local.cost_cdc_extended_retention_gb_months
  kinesis_channel_processed_gb         = local.cost_cdc_change_gb_month
  fargate_vcpu_hours                   = local.cdc_pipeline == "debezium" ? local.cdc_debezium_cpu / 1024 * 730 : 0
  fargate_memory_gb_hours              = local.cdc_pipeline == "debezium" ? local.cdc_debezium_memory / 1024 * 730 : 0
  vpc_endpoint_hours                   = local.cost_cdc_endpoint_count * 730
  s3tables_storage_gb                  = local.cost_cdc_change_gb_month
}

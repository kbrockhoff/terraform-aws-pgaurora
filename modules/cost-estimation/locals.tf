# ----
# Cost calculation
# ----

locals {
  # The parent passes a provider pinned to us-east-1, where the Pricing API is available
  pricing_enabled = var.enabled

  # Region prefix of Aurora usagetypes, e.g. "" in us-east-1 and "EU-" in eu-west-1
  aurora_usage_prefix = local.pricing_enabled ? try(trimsuffix(
    jsondecode(data.aws_pricing_product.aurora_usage_prefix[0].result).product.attributes.usagetype,
    "Aurora:StorageUsage",
  ), "") : ""

  # I/O-Optimized clusters are not billed per I/O request
  aurora_io_requests = var.aurora_io_optimized ? 0 : var.aurora_io_requests

  # RDS Proxy bills a Serverless v2 cluster per ACU and a provisioned cluster per instance vCPU
  rds_proxy_serverless = var.aurora_compute_model == "serverless"

  # Lookups that ran; a lookup is skipped when its quantity is zero
  pricing_results = local.pricing_enabled ? merge(
    var.aurora_instance_hours > 0 ? { aurora_instance_hours = data.aws_pricing_product.aurora_instance_hours[0].result } : {},
    var.aurora_serverless_acu_hours > 0 ? { aurora_serverless_acu_hours = data.aws_pricing_product.aurora_serverless_acu_hours[0].result } : {},
    var.aurora_storage_gb > 0 ? { aurora_storage = data.aws_pricing_product.aurora_storage[0].result } : {},
    local.aurora_io_requests > 0 ? { aurora_io_requests = data.aws_pricing_product.aurora_io_requests[0].result } : {},
    var.aurora_backup_storage_gb > 0 ? { aurora_backup_storage = data.aws_pricing_product.aurora_backup_storage[0].result } : {},
    var.rds_proxy_monthly_hours > 0 ? { rds_proxy_capacity = data.aws_pricing_product.rds_proxy_capacity[0].result } : {},
    var.secretsmanager_secret_count > 0 ? { secretsmanager_secrets = data.aws_pricing_product.secretsmanager_secrets[0].result } : {},
    var.lambda_requests > 0 ? { lambda_requests = data.aws_pricing_product.lambda_requests[0].result } : {},
    var.lambda_duration_gb_seconds > 0 ? { lambda_duration = data.aws_pricing_product.lambda_duration[0].result } : {},
    var.kms_key_count > 0 ? { kms_keys = data.aws_pricing_product.kms_keys[0].result } : {},
    var.cloudwatch_log_ingestion_gb > 0 ? { cloudwatch_log_ingestion = data.aws_pricing_product.cloudwatch_log_ingestion[0].result } : {},
    var.cloudwatch_alarm_count > 0 ? { cloudwatch_alarms = data.aws_pricing_product.cloudwatch_alarms[0].result } : {},
    var.sns_requests > 0 ? { sns_requests = data.aws_pricing_product.sns_requests[0].result } : {},
  ) : {}

  # us-east-1 on-demand prices in USD, used only when a result cannot be parsed
  default_unit_prices = {
    aurora_instance_hours       = 0.276      # per instance-hour, db.r8g.large Standard
    aurora_serverless_acu_hours = 0.12       # per ACU-hour, Standard
    aurora_storage              = 0.10       # per GB-month, Standard
    aurora_io_requests          = 0.0000002  # per I/O request
    aurora_backup_storage       = 0.021      # per GB-month
    rds_proxy_capacity          = 0.015      # per vCPU-hour or ACU-hour
    secretsmanager_secrets      = 0.40       # per secret-month
    lambda_requests             = 0.0000002  # per request
    lambda_duration             = 0.00001667 # per GB-second, x86_64
    kms_keys                    = 1.00       # per key-month
    cloudwatch_log_ingestion    = 0.50       # per GB ingested
    cloudwatch_alarms           = 0.10       # per standard alarm-month
    sns_requests                = 0.0000005  # per request beyond the free tier
  }

  # Paid price tiers of each product's on-demand offer. $0 free tiers are account-wide,
  # so they are not credited to a single module.
  paid_price_dimensions = {
    for k, r in local.pricing_results : k => try([
      for d in values(values(jsondecode(r).terms.OnDemand)[0].priceDimensions) : d
      if tonumber(d.pricePerUnit.USD) > 0
    ], [])
  }

  # Unit price of the lowest paid tier per component
  unit_prices = {
    for k, default in local.default_unit_prices : k => try([
      for d in local.paid_price_dimensions[k] : tonumber(d.pricePerUnit.USD)
      if tonumber(d.beginRange) == min([for t in local.paid_price_dimensions[k] : tonumber(t.beginRange)]...)
    ][0], default)
  }

  # vCPUs of the provisioned instance class, from its pricing product
  aurora_instance_vcpus = try(tonumber(jsondecode(local.pricing_results.aurora_instance_hours).product.attributes.vcpu), 2)

  # Average capacity behind the proxy: ACUs (8 ACU minimum) or vCPUs across all instances
  rds_proxy_capacity_hours = local.rds_proxy_serverless ? (
    max(8, var.aurora_serverless_acu_hours / 730) * var.rds_proxy_monthly_hours
    ) : (
    local.aurora_instance_vcpus * var.aurora_instance_hours / 730 * var.rds_proxy_monthly_hours
  )

  costs = {
    aurora_instance_hours       = var.aurora_instance_hours * local.unit_prices.aurora_instance_hours
    aurora_serverless_acu_hours = var.aurora_serverless_acu_hours * local.unit_prices.aurora_serverless_acu_hours
    aurora_storage              = var.aurora_storage_gb * local.unit_prices.aurora_storage
    aurora_io_requests          = local.aurora_io_requests * local.unit_prices.aurora_io_requests
    aurora_backup_storage       = var.aurora_backup_storage_gb * local.unit_prices.aurora_backup_storage
    rds_proxy_capacity          = local.rds_proxy_capacity_hours * local.unit_prices.rds_proxy_capacity
    secretsmanager_secrets      = var.secretsmanager_secret_count * local.unit_prices.secretsmanager_secrets
    lambda_requests             = var.lambda_requests * local.unit_prices.lambda_requests
    lambda_duration             = var.lambda_duration_gb_seconds * local.unit_prices.lambda_duration
    kms_keys                    = var.kms_key_count * local.unit_prices.kms_keys
    cloudwatch_log_ingestion    = var.cloudwatch_log_ingestion_gb * local.unit_prices.cloudwatch_log_ingestion
    cloudwatch_alarms           = var.cloudwatch_alarm_count * local.unit_prices.cloudwatch_alarms
    sns_requests                = var.sns_requests * local.unit_prices.sns_requests
  }

  total_monthly_cost = sum(values(local.costs))
}

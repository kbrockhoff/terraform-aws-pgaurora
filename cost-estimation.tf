# ----
# Pricing Calculator
# ----

module "pricing" {
  source = "./modules/cost-estimation"

  providers = {
    aws = aws.pricing
  }

  enabled                 = var.enabled && var.cost_estimation_config.enabled
  region                  = local.region
  kms_key_count           = var.enabled && var.encryption_config.create_kms_key ? 1 : 0
  cloudwatch_metric_count = local.effective_alarms_enabled && var.enabled ? 5 : 0
  cloudwatch_alarm_count  = local.effective_alarms_enabled && var.enabled ? 3 : 0
}

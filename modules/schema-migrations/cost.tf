# ----
# Monthly cost estimate (Principle III, Principle X), from cost_assumptions. Idle cost is storage,
# logs and the alarm; each run adds a few minutes of Fargate.
# ----

locals {
  cost_task_hours = var.cost_assumptions.runs_per_month * var.cost_assumptions.minutes_per_run / 60
  # Drift checks: about one run a day for a daily schedule; counted as part of runs_per_month
  cost_scheduler_invocations = var.drift_check.schedule != null ? 30 : 0
}

module "cost_estimation" {
  source = "../cost-estimation"

  providers = {
    aws = aws.pricing
  }

  enabled = var.enabled && var.cost_assumptions.enabled
  region  = local.region

  fargate_vcpu_hours          = local.cost_task_hours * var.runner.cpu / 1024
  fargate_memory_gb_hours     = local.cost_task_hours * var.runner.memory / 1024
  ecr_storage_gb              = local.use_pull_through ? 0.3 : 0
  s3_storage_gb               = 0.1
  cloudwatch_log_ingestion_gb = 0.02
  cloudwatch_alarm_count      = local.alarms_enabled ? 1 : 0
  scheduler_invocations       = local.cost_scheduler_invocations
}

# ----
# Failure alarm and the optional drift schedule (FR-027, FR-028). The runner always ends with a
# "MIGRATION_RESULT status=<s>" log line; abandoned runs are reported by the next run's sweep.
# ----

locals {
  failure_statuses = ["failed", "lock_timeout", "bundle_rejected", "destructive_blocked", "drift", "abandoned"]
  metric_namespace = "PgAurora/SchemaMigrations"
  # Term-pattern filters cannot set dimensions, so the metric name carries the instance
  metric_name = "RunFailures-${var.name_prefix}-${var.instance_name}"
}

resource "aws_cloudwatch_log_metric_filter" "failed" {
  for_each = var.enabled ? toset(local.failure_statuses) : toset([])

  name           = "${local.base_name}-${replace(each.value, "_", "-")}"
  log_group_name = aws_cloudwatch_log_group.this[0].name
  pattern        = "\"MIGRATION_RESULT status=${each.value}\""

  metric_transformation {
    name          = local.metric_name
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "failed" {
  count = local.alarms_enabled ? 1 : 0

  alarm_name          = "${local.base_name}-failed"
  alarm_description   = "A ${var.name_prefix} ${var.instance_name} schema migration run failed, timed out waiting for the lock, was rejected or blocked, or never reported"
  namespace           = local.metric_namespace
  metric_name         = local.metric_name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarms.sns_topic_arn]
  ok_actions          = [var.alarms.sns_topic_arn]

  tags = local.tags

  lifecycle {
    precondition {
      condition     = var.alarms.sns_topic_arn != ""
      error_message = "alarms.sns_topic_arn is required when the failure alarm is enabled (the default in Production and MissionCritical); pass the cluster module's alarm_topic_arn output or set alarms.enabled = false."
    }
  }

  depends_on = [aws_cloudwatch_log_metric_filter.failed]
}

resource "aws_scheduler_schedule" "drift" {
  count = var.enabled && var.drift_check.schedule != null ? 1 : 0
  #checkov:skip=CKV_AWS_297:The schedule input holds only the mode, a run ID and the actor; nothing sensitive to encrypt

  name        = "${local.base_name}-drift"
  description = "Compares the ${var.name_prefix} ${var.instance_name} schema with the last applied snapshot"

  schedule_expression = var.drift_check.schedule
  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = local.ecs_cluster_arn
    role_arn = aws_iam_role.scheduler[0].arn

    ecs_parameters {
      # Without a revision, the latest active revision runs
      task_definition_arn = trimsuffix(aws_ecs_task_definition.this[0].arn, ":${aws_ecs_task_definition.this[0].revision}")
      launch_type         = "FARGATE"
      task_count          = 1

      network_configuration {
        subnets          = var.network.subnet_ids
        security_groups  = [aws_security_group.runner[0].id]
        assign_public_ip = false
      }
    }

    input = jsonencode({
      containerOverrides = [{
        name = local.container_name
        environment = [
          { name = "MODE", value = "drift" },
          { name = "RUN_ID", value = "sched-<aws.scheduler.scheduled-time>" },
          { name = "ACTOR", value = "scheduler" },
        ]
      }]
    })

    retry_policy {
      maximum_retry_attempts = 0
    }
  }
}

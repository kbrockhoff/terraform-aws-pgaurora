# ----
# Pipeline alarms (FR-018): no running task (Container Insights tiers) and task failures (all tiers)
# ----

resource "aws_cloudwatch_metric_alarm" "running_tasks" {
  count = local.alarms_enabled && local.container_insights ? 1 : 0

  alarm_name          = "${local.base_name}-not-running"
  alarm_description   = "No Debezium Server task is running for ${var.name_prefix}; changes are accumulating in the replication slot"
  namespace           = "ECS/ContainerInsights"
  metric_name         = "RunningTaskCount"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 5
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  dimensions = {
    ClusterName = aws_ecs_cluster.this[0].name
    ServiceName = aws_ecs_service.this[0].name
  }
  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = var.tags
}

# A stopped task with a non-zero exit code means Debezium Server failed (not a scheduled redeploy)
resource "aws_cloudwatch_event_rule" "task_failed" {
  count = local.alarms_enabled && var.alarms.sns_topic_arn != "" ? 1 : 0

  name        = "${local.base_name}-task-failed"
  description = "Debezium Server task for ${var.name_prefix} stopped with an error"
  event_pattern = jsonencode({
    source        = ["aws.ecs"]
    "detail-type" = ["ECS Task State Change"]
    detail = {
      clusterArn = [aws_ecs_cluster.this[0].arn]
      lastStatus = ["STOPPED"]
      containers = {
        exitCode = [{ "anything-but" = [0] }]
      }
    }
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "task_failed" {
  count = local.alarms_enabled && var.alarms.sns_topic_arn != "" ? 1 : 0

  rule = aws_cloudwatch_event_rule.task_failed[0].name
  arn  = var.alarms.sns_topic_arn
}

# ----
# Pipeline alarms (FR-018): replication latency and task failure or state change notifications
# ----

resource "aws_cloudwatch_metric_alarm" "latency" {
  for_each = local.alarms_enabled ? toset(["CDCLatencySource", "CDCLatencyTarget"]) : toset([])

  alarm_name          = "${local.base_name}-${lower(trimprefix(each.key, "CDC"))}"
  alarm_description   = "DMS ${each.key} above ${var.alarms.latency_threshold_seconds} seconds for ${local.base_name}"
  namespace           = "AWS/DMS"
  metric_name         = each.key
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarms.latency_threshold_seconds
  treat_missing_data  = "breaching" # No data means the task is not running
  dimensions = {
    ReplicationInstanceIdentifier = local.base_name
    ReplicationTaskIdentifier     = local.task_resource_identifier
  }
  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = var.tags
}

resource "aws_dms_event_subscription" "task" {
  count = local.alarms_enabled && var.alarms.sns_topic_arn != "" ? 1 : 0

  name             = "${local.base_name}-task"
  sns_topic_arn    = var.alarms.sns_topic_arn
  source_type      = "replication-task"
  source_ids       = [aws_dms_replication_task.this[0].replication_task_id]
  event_categories = ["failure", "state change"]

  tags = var.tags
}

resource "aws_dms_event_subscription" "instance" {
  count = local.alarms_enabled && var.alarms.sns_topic_arn != "" ? 1 : 0

  name             = "${local.base_name}-instance"
  sns_topic_arn    = var.alarms.sns_topic_arn
  source_type      = "replication-instance"
  source_ids       = [aws_dms_replication_instance.this[0].replication_instance_id]
  event_categories = ["failure", "failover", "low storage"]

  tags = var.tags
}

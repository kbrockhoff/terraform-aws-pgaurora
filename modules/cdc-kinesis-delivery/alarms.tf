# ----
# Delivery alarms (FR-018): freshness, failed rows and dead letters, per channel and stream
# ----

locals {
  delivery_alarms = var.enabled && var.alarms.enabled ? {
    freshness = {
      metric      = "DeliveryToIceberg.DataFreshness"
      statistic   = "Maximum"
      threshold   = var.alarms.freshness_threshold_seconds
      periods     = 3
      description = "Changes are reaching the raw table more than ${var.alarms.freshness_threshold_seconds} seconds after they were written to ${local.stream_name}"
    }
    failed-rows = {
      metric      = "DeliveryToIceberg.FailedRowCount"
      statistic   = "Sum"
      threshold   = 0
      periods     = 1
      description = "The channel failed to write change records from ${local.stream_name} to the raw table"
    }
    dead-letters = {
      metric      = "DeliveryToIceberg.DLQDeliverySuccess"
      statistic   = "Sum"
      threshold   = 0
      periods     = 1
      description = "Change records from ${local.stream_name} were sent to the dead-letter bucket"
    }
  } : {}
}

resource "aws_cloudwatch_metric_alarm" "delivery" {
  for_each = local.delivery_alarms

  alarm_name          = "${local.base_name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = "AWS/Kinesis"
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  dimensions = {
    ChannelName = local.channel_name
    StreamName  = local.stream_name
  }
  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = var.tags
}

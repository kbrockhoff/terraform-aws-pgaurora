# ----
# Delivery alarms (FR-018): freshness, failed rows and dead letters, per channel and stream, or per
# Firehose stream (which has no dead-letter metric: its failed rows are the ones it backs up to S3)
# ----

locals {
  delivery_metrics = local.use_firehose ? {
    namespace  = "AWS/Firehose"
    dimensions = tomap({ DeliveryStreamName = local.base_name })
    } : {
    namespace  = "AWS/Kinesis"
    dimensions = tomap({ ChannelName = local.channel_name, StreamName = local.stream_name })
  }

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
      description = "Change records from ${local.stream_name} failed to reach the raw table${local.use_firehose ? " and were backed up to the dead-letter bucket" : ""}"
    }
    dead-letters = local.use_firehose ? null : {
      metric      = "DeliveryToIceberg.DLQDeliverySuccess"
      statistic   = "Sum"
      threshold   = 0
      periods     = 1
      description = "Change records from ${local.stream_name} were sent to the dead-letter bucket"
    }
  } : {}
}

resource "aws_cloudwatch_metric_alarm" "delivery" {
  for_each = { for k, v in local.delivery_alarms : k => v if v != null }

  alarm_name          = "${local.base_name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = local.delivery_metrics.namespace
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  dimensions          = local.delivery_metrics.dimensions
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = var.tags
}

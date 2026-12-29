# ----
# Alarms and availability notifications (FR-022). On by default for Production and MissionCritical.
# ----

# SNS topic for alarm notifications (only created if no external topic provided)
resource "aws_sns_topic" "alarms" {
  count = local.create_sns_topic ? 1 : 0

  name              = "${local.name_prefix}-alarms"
  kms_master_key_id = local.kms_key_id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alarms"
  })
}

locals {
  alarm_instances = var.enabled && local.effective_alarms_enabled ? local.instances : {}
  alarm_actions   = local.alarm_sns_topic_arn == "" ? [] : [local.alarm_sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu" {
  for_each = local.is_serverless ? {} : local.alarm_instances

  alarm_name          = "${local.cluster_identifier}-${each.key}-cpu"
  alarm_description   = "CPU utilization above ${var.alarms_config.cpu_percent}% on ${local.cluster_identifier}-${each.key}"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarms_config.cpu_percent
  treat_missing_data  = "missing"
  dimensions          = { DBInstanceIdentifier = aws_rds_cluster_instance.main[each.key].identifier }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "acu" {
  for_each = local.is_serverless ? local.alarm_instances : {}

  alarm_name          = "${local.cluster_identifier}-${each.key}-acu"
  alarm_description   = "Serverless capacity above ${var.alarms_config.acu_percent}% of maximum on ${local.cluster_identifier}-${each.key}"
  namespace           = "AWS/RDS"
  metric_name         = "ACUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarms_config.acu_percent
  treat_missing_data  = "notBreaching" # No data while auto-paused
  dimensions          = { DBInstanceIdentifier = aws_rds_cluster_instance.main[each.key].identifier }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "memory" {
  for_each = local.alarm_instances

  alarm_name          = "${local.cluster_identifier}-${each.key}-memory"
  alarm_description   = "Freeable memory below ${floor(var.alarms_config.freeable_memory_bytes / 1048576)} MiB on ${local.cluster_identifier}-${each.key}"
  namespace           = "AWS/RDS"
  metric_name         = "FreeableMemory"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  comparison_operator = "LessThanThreshold"
  threshold           = var.alarms_config.freeable_memory_bytes
  treat_missing_data  = local.is_serverless ? "notBreaching" : "missing"
  dimensions          = { DBInstanceIdentifier = aws_rds_cluster_instance.main[each.key].identifier }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "local_storage" {
  for_each = local.alarm_instances

  alarm_name          = "${local.cluster_identifier}-${each.key}-local-storage"
  alarm_description   = "Free local storage below ${floor(var.alarms_config.free_local_storage_bytes / 1073741824)} GiB on ${local.cluster_identifier}-${each.key}"
  namespace           = "AWS/RDS"
  metric_name         = "FreeLocalStorage"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = var.alarms_config.free_local_storage_bytes
  treat_missing_data  = local.is_serverless ? "notBreaching" : "missing"
  dimensions          = { DBInstanceIdentifier = aws_rds_cluster_instance.main[each.key].identifier }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = local.common_tags
}

# Anomaly detection: connection counts vary too much by workload for a fixed threshold
resource "aws_cloudwatch_metric_alarm" "connections" {
  for_each = local.alarm_instances

  alarm_name          = "${local.cluster_identifier}-${each.key}-connections"
  alarm_description   = "Database connections outside the expected band on ${local.cluster_identifier}-${each.key}"
  comparison_operator = "LessThanLowerOrGreaterThanUpperThreshold"
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  threshold_metric_id = "band"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  metric_query {
    id          = "band"
    expression  = "ANOMALY_DETECTION_BAND(m1, ${var.alarms_config.connections_band_width})"
    label       = "DatabaseConnections (expected)"
    return_data = true
  }

  metric_query {
    id          = "m1"
    return_data = true
    metric {
      namespace   = "AWS/RDS"
      metric_name = "DatabaseConnections"
      period      = 60
      stat        = "Average"
      dimensions  = { DBInstanceIdentifier = aws_rds_cluster_instance.main[each.key].identifier }
    }
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "replica_lag" {
  count = var.enabled && local.effective_alarms_enabled && local.effective_reader_count > 0 ? 1 : 0

  alarm_name          = "${local.cluster_identifier}-replica-lag"
  alarm_description   = "Maximum reader lag above ${var.alarms_config.replica_lag_ms} ms on ${local.cluster_identifier}"
  namespace           = "AWS/RDS"
  metric_name         = "AuroraReplicaLagMaximum"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarms_config.replica_lag_ms
  treat_missing_data  = "missing"
  dimensions          = { DBClusterIdentifier = aws_rds_cluster.main[0].id }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = local.common_tags
}

# ----
# Change data capture (FR-010): a lagging slot holds WAL until max_slot_wal_keep_size invalidates it.
# Warns at half the cap, so there is time to restart the consumer before changes are lost.
# ----

locals {
  cdc_alarm_definitions = local.cdc_alarms_enabled ? {
    slot-lag = {
      metric      = "OldestReplicationSlotLag"
      threshold   = local.cdc_wal_keep_size_gb * 1073741824 * 0.5
      description = "The oldest replication slot on ${local.cluster_identifier} is more than half of the ${local.cdc_wal_keep_size_gb} GiB WAL cap behind; the slot is invalidated at the cap"
    }
    transaction-logs = {
      metric      = "TransactionLogsDiskUsage"
      threshold   = local.cdc_wal_keep_size_gb * 1073741824 * 0.75
      description = "WAL retained for replication on ${local.cluster_identifier} is above 75% of the ${local.cdc_wal_keep_size_gb} GiB cap"
    }
  } : {}
}

resource "aws_cloudwatch_metric_alarm" "cdc" {
  for_each = local.cdc_alarm_definitions

  alarm_name          = "${local.cluster_identifier}-cdc-${each.key}"
  alarm_description   = each.value.description
  namespace           = "AWS/RDS"
  metric_name         = each.value.metric
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  # Logical replication runs on the writer, whichever instance holds that role after a failover
  dimensions    = { DBClusterIdentifier = aws_rds_cluster.main[0].id, Role = "WRITER" }
  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.common_tags
}

# ----
# Availability notifications: failover, failure, maintenance, recovery (FR-022)
# ----

resource "aws_db_event_subscription" "cluster" {
  count = var.enabled && local.effective_alarms_enabled ? 1 : 0

  name             = "${local.name_prefix}-cluster-events"
  sns_topic        = local.alarm_sns_topic_arn
  source_type      = "db-cluster"
  source_ids       = [aws_rds_cluster.main[0].id]
  event_categories = ["failover", "failure", "notification", "maintenance"]

  tags = local.common_tags
}

resource "aws_db_event_subscription" "instances" {
  count = var.enabled && local.effective_alarms_enabled ? 1 : 0

  name             = "${local.name_prefix}-instance-events"
  sns_topic        = local.alarm_sns_topic_arn
  source_type      = "db-instance"
  source_ids       = [for i in aws_rds_cluster_instance.main : i.identifier]
  event_categories = ["availability", "failover", "failure", "low storage", "recovery", "restoration"]

  tags = local.common_tags
}

# The module topic accepts publishes from CloudWatch alarms, RDS events and CDC pipeline events
# (DMS event subscriptions, the Debezium task-failure rule) in this account only
data "aws_iam_policy_document" "alarms_topic" {
  count = local.create_sns_topic ? 1 : 0

  statement {
    sid       = "AllowAccountPublishers"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alarms[0].arn]
    principals {
      type = "Service"
      identifiers = concat(
        [
          "cloudwatch.${local.dns_suffix}",
          "events.rds.${local.dns_suffix}",
        ],
        local.cdc_event_publishers,
      )
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alarms" {
  count = local.create_sns_topic ? 1 : 0

  arn    = aws_sns_topic.alarms[0].arn
  policy = data.aws_iam_policy_document.alarms_topic[0].json
}

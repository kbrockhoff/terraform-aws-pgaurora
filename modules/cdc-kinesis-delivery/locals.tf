data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  base_name    = "${var.name_prefix}-cdc-${var.pipeline}"
  stream_name  = local.base_name
  channel_name = local.base_name

  # channel: a Kinesis channel writes a streaming table it creates (records need a top-level
  # timestamp to partition on). firehose: a Lambda reshapes each record and Data Firehose writes a
  # table this module creates.
  use_channel  = var.enabled && var.delivery_method == "channel"
  use_firehose = var.enabled && var.delivery_method == "firehose"

  # Per pipeline and method, so switching never creates a name that still exists
  log_group_name = "/aws/cdc/${var.name_prefix}/${var.pipeline}/${var.delivery_method}"

  data_tags = merge(var.tags, var.data_tags)

  alarm_actions = var.alarms.sns_topic_arn == "" ? [] : [var.alarms.sns_topic_arn]
}

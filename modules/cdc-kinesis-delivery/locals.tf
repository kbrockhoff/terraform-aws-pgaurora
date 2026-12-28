data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  base_name    = "${var.name_prefix}-cdc-${var.pipeline}"
  stream_name  = local.base_name
  channel_name = local.base_name
  # Per pipeline, so switching between dms and debezium never creates a name that still exists
  log_group_name = "/aws/cdc/${var.name_prefix}/${var.pipeline}/channel"

  data_tags = merge(var.tags, var.data_tags)

  alarm_actions = var.alarms.sns_topic_arn == "" ? [] : [var.alarms.sns_topic_arn]
}

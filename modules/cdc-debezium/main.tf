# ----
# Shared delivery: Kinesis stream, Glue schema, channel and DLQ (modules/cdc-kinesis-delivery)
# ----

module "delivery" {
  source = "../cdc-kinesis-delivery"

  enabled     = var.enabled
  name_prefix = var.name_prefix
  pipeline    = "debezium"
  tags        = var.tags
  data_tags   = var.data_tags

  kms_key_arn               = var.kms_key_arn
  table_bucket_arn          = var.table_bucket_arn
  table_writer_role_arn     = var.table_writer_role_arn
  namespace                 = local.namespace
  table_name                = var.delivery.table_name
  schema_definition         = file("${path.module}/schemas/debezium-raw.json")
  partition_source_column   = "ts_ms"
  data_freshness_seconds    = var.delivery.data_freshness_seconds
  stream_retention_hours    = local.stream_retention_hours
  subscriber_principal_arns = var.delivery.subscriber_principal_arns
  remove_table_on_destroy   = var.delivery.remove_table_on_destroy
  log_retention_days        = var.log_retention_days

  alarms = {
    enabled       = local.alarms_enabled
    sns_topic_arn = var.alarms.sns_topic_arn
  }
}

# ----
# ECS cluster and logs
# ----

resource "aws_cloudwatch_log_group" "this" {
  count = var.enabled ? 1 : 0

  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(var.tags, {
    Name = local.log_group_name
  })
}

resource "aws_ecs_cluster" "this" {
  #checkov:skip=CKV_AWS_65:Container Insights follows the environment tier (on for Production and MissionCritical) to keep development costs down
  count = var.enabled ? 1 : 0

  name = local.base_name

  setting {
    name  = "containerInsights"
    value = local.container_insights ? "enabled" : "disabled"
  }

  tags = merge(var.tags, {
    Name = local.base_name
  })
}

# ----
# Shared delivery: Kinesis stream, Glue schema, channel and DLQ (modules/cdc-kinesis-delivery)
# ----

module "delivery" {
  source = "../cdc-kinesis-delivery"

  enabled     = var.enabled
  name_prefix = var.name_prefix
  pipeline    = "dms"
  tags        = var.tags
  data_tags   = var.data_tags

  kms_key_arn               = var.kms_key_arn
  table_bucket_arn          = var.table_bucket_arn
  namespace                 = local.namespace
  table_name                = var.delivery.table_name
  schema_definition         = file("${path.module}/schemas/dms-raw.json")
  partition_source_column   = "metadata.timestamp"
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
# Replication instance (FR-022)
# ----

resource "aws_dms_replication_subnet_group" "this" {
  count = var.enabled ? 1 : 0

  replication_subnet_group_id          = local.base_name
  replication_subnet_group_description = "Private subnets for the ${var.name_prefix} CDC replication instance"
  subnet_ids                           = var.network.subnet_ids

  tags = merge(var.tags, {
    Name = local.base_name
  })

  # DMS needs dms-vpc-role before it can create a subnet group
  depends_on = [aws_iam_role_policy_attachment.dms_vpc]
}

resource "aws_dms_replication_instance" "this" {
  count = var.enabled ? 1 : 0

  replication_instance_id     = local.base_name
  replication_instance_class  = local.instance_class
  engine_version              = var.replication.engine_version
  allocated_storage           = local.allocated_storage
  multi_az                    = local.multi_az
  kms_key_arn                 = var.kms_key_arn
  publicly_accessible         = false
  replication_subnet_group_id = aws_dms_replication_subnet_group.this[0].id
  vpc_security_group_ids      = [aws_security_group.pipeline[0].id]
  auto_minor_version_upgrade  = true
  apply_immediately           = true

  tags = merge(local.data_tags, {
    Name = local.base_name
  })

  depends_on = [aws_iam_role_policy_attachment.dms_cloudwatch_logs]
}

# CA bundle for verify-full TLS to the cluster
resource "aws_dms_certificate" "rds" {
  count = var.enabled ? 1 : 0

  certificate_id  = "${local.base_name}-rds-ca"
  certificate_pem = local.ca_certificate_pem

  tags = var.tags
}

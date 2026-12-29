# ----
# Source (Aurora PostgreSQL, logical replication) and target (Kinesis) endpoints
# ----

resource "aws_dms_endpoint" "source" {
  count = var.enabled ? 1 : 0

  endpoint_id   = "${local.base_name}-source"
  kms_key_arn   = var.kms_key_arn
  endpoint_type = "source"
  engine_name   = "aurora-postgresql"
  database_name = var.source_database.database_name

  # Host, port and credentials come from the secret at connect time, so rotation needs no change here
  secrets_manager_arn             = var.source_database.secret_arn
  secrets_manager_access_role_arn = aws_iam_role.secrets_access[0].arn

  ssl_mode        = "verify-full"
  certificate_arn = aws_dms_certificate.rds[0].certificate_arn

  postgres_settings {
    # DMS supports test_decoding and pglogical, and creates and manages its own slot
    plugin_name = "test-decoding"
    # DDL capture needs event triggers that only rds_superuser can create; schema changes still
    # arrive as new columns in the row images (FR-017)
    capture_ddls        = false
    heartbeat_enable    = true
    heartbeat_frequency = 5
    heartbeat_schema    = var.source_database.heartbeat_schema
  }

  tags = var.tags

  depends_on = [aws_iam_role_policy.secrets_access]
}

resource "aws_dms_endpoint" "target" {
  #checkov:skip=CKV_AWS_296:A Kinesis endpoint holds no credentials, so DMS stores no KMS key for it (setting one replaces the endpoint on every plan); the stream is encrypted with the module key
  count = var.enabled ? 1 : 0

  endpoint_id   = "${local.base_name}-target"
  endpoint_type = "target"
  engine_name   = "kinesis"

  extra_connection_attributes = local.kinesis_endpoint_override

  kinesis_settings {
    stream_arn                     = module.delivery.stream_arn
    service_access_role_arn        = aws_iam_role.kinesis_target[0].arn
    message_format                 = "json-unformatted"
    include_transaction_details    = true
    include_partition_value        = true
    include_null_and_empty         = true
    use_large_integer_value        = true
    include_control_details        = false
    include_table_alter_operations = false
    partition_include_schema_table = true
  }

  tags = var.tags

  depends_on = [aws_iam_role_policy.kinesis_target]
}

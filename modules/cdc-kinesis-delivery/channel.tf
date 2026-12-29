# ----
# Glue schema and Kinesis channel delivering the stream to an S3 Tables streaming table (FR-013 - FR-016)
# ----

resource "aws_glue_registry" "this" {
  count = local.use_channel ? 1 : 0

  registry_name = local.base_name
  description   = "Raw change record schema for ${local.stream_name}"

  tags = var.tags
}

resource "aws_glue_schema" "this" {
  count = local.use_channel ? 1 : 0

  schema_name       = "${local.base_name}-raw"
  registry_arn      = aws_glue_registry.this[0].arn
  data_format       = "JSON"
  compatibility     = "NONE"
  schema_definition = var.schema_definition
  description       = "Raw ${var.pipeline} change records. The channel drops fields the schema does not declare."

  tags = var.tags
}

# Delivery log group for either method (the name keeps the resource address stable for channels)
resource "aws_cloudwatch_log_group" "channel" {
  count = var.enabled ? 1 : 0

  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(var.tags, {
    Name = local.log_group_name
  })
}

# The namespace may already exist (shared bucket) and outlives the pipeline when the table is kept,
# so it is created idempotently instead of managed as a resource. The channel creates its streaming
# table; for Firehose the script creates the table too, with the given columns, so it can be kept on
# destroy like a channel's.
resource "terraform_data" "table" {
  count = var.enabled ? 1 : 0

  # Everything the destroy step needs is recorded here, because destroy provisioners can only read self
  input = {
    region           = local.region
    table_bucket_arn = var.table_bucket_arn
    namespace        = var.namespace
    table_name       = var.table_name
    remove_table     = var.remove_table_on_destroy
    script           = "${path.module}/scripts/table-lifecycle.sh"
    table_metadata   = local.use_firehose ? jsonencode(jsondecode(var.firehose.table_metadata_json)) : ""
    kms_key_arn      = var.kms_key_arn
  }

  # Switching methods changes who creates the table. The list is unchanged for channels, so existing
  # channel pipelines are not replaced (replacement runs the destroy step, which may remove the table).
  # Later schema edits in table_metadata are not applied to an existing table.
  triggers_replace = concat(
    [var.table_bucket_arn, var.namespace, var.table_name],
    local.use_firehose ? ["firehose"] : [],
  )

  provisioner "local-exec" {
    command = "sh '${self.input.script}' create"
    environment = {
      REGION           = self.input.region
      TABLE_BUCKET_ARN = self.input.table_bucket_arn
      NAMESPACE        = self.input.namespace
      TABLE_NAME       = self.input.table_name
      TABLE_METADATA   = self.input.table_metadata
      KMS_KEY_ARN      = self.input.kms_key_arn
    }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "sh '${self.input.script}' destroy"
    environment = {
      REGION           = self.input.region
      TABLE_BUCKET_ARN = self.input.table_bucket_arn
      NAMESPACE        = self.input.namespace
      TABLE_NAME       = self.input.table_name
      REMOVE_TABLE     = tostring(self.input.remove_table)
    }
  }
}

resource "awscc_kinesis_channel" "this" {
  count = local.use_channel ? 1 : 0

  channel_name               = local.channel_name
  service_execution_role_arn = aws_iam_role.channel[0].arn

  stream_configuration_list = [{
    stream_arn = aws_kinesis_stream.this[0].arn
    record_configuration = {
      record_format_type = "JSON"
      gsr_schema_arn     = aws_glue_schema.this[0].arn
    }
  }]

  s3_tables_destination_configuration = {
    data_freshness_in_seconds = var.data_freshness_seconds
    dead_letter_queue_s3_configuration = {
      bucket_arn            = aws_s3_bucket.dlq[0].arn
      error_output_prefix   = "errors/"
      expected_bucket_owner = local.account_id
    }
    s3_tables_configuration_list = [{
      table_bucket_arn = var.table_bucket_arn
      namespace        = var.namespace
      table_name       = var.table_name
      compression_type = "ZSTD"
      partition_spec = {
        partition_fields = [{
          source_name = var.partition_source_column
          transform   = "TIME_HOUR"
        }]
      }
    }]
  }

  encryption_configuration = {
    encryption_type = "KMS"
    key_id          = var.kms_key_arn
  }

  logging_configuration = {
    cloudwatch_logs = {
      enabled        = true
      log_group_name = aws_cloudwatch_log_group.channel[0].name
    }
  }

  tags = [for k, v in local.data_tags : { key = k, value = v }]

  depends_on = [
    aws_iam_role_policy.channel,
    aws_s3_bucket_policy.dlq,
    terraform_data.table,
  ]
}

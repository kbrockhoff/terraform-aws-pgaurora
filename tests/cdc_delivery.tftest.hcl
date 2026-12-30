# Real providers: tests plan against a live AWS session (AWS_PROFILE or CI's OIDC role).
provider "aws" {
  region = "us-east-1"
}

provider "awscc" {
  region = "us-east-1"
}

variables {
  name_prefix           = "test"
  pipeline              = "dms"
  kms_key_arn           = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
  table_writer_role_arn = "arn:aws:iam::123456789012:role/lake/test-writer"
  namespace             = "test"
  table_name            = "cdc_raw_dms"
  delivery_method       = "firehose"
  firehose = {
    table_metadata_json   = file("./modules/cdc-dms/schemas/dms-raw-table.json")
    transform_source_path = "./modules/cdc-dms/functions/dms_transform.py"
  }
}

run "firehose_delivery" {
  command = plan
  module {
    source = "./modules/cdc-kinesis-delivery"
  }

  assert {
    condition     = length(awscc_kinesis_channel.this) == 0 && length(aws_glue_schema.this) == 0 && length(aws_iam_role_policy.channel) == 0
    error_message = "The firehose method creates no channel, schema or channel policy"
  }

  assert {
    condition     = aws_kinesis_firehose_delivery_stream.this[0].destination == "iceberg" && aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].destination_table_configuration[0].database_name == "test" && aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].destination_table_configuration[0].table_name == "cdc_raw_dms"
    error_message = "Firehose must write test.cdc_raw_dms"
  }

  assert {
    condition     = endswith(aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].catalog_arn, ":catalog/s3tablescatalog/test-lake")
    error_message = "Firehose must use the table bucket's federated S3 Tables catalog"
  }

  assert {
    condition     = aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].processing_configuration[0].processors[0].type == "Lambda" && aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].s3_backup_mode == "FailedDataOnly"
    error_message = "Records pass through the transform, and failed rows are backed up to the dead-letter bucket"
  }

  assert {
    condition     = aws_lambda_function.transform[0].handler == "transform.handler" && length(aws_lambda_function.transform[0].vpc_config) == 0
    error_message = "The transform runs the packaged handler outside the VPC"
  }

  assert {
    condition     = jsondecode(terraform_data.table[0].input.table_metadata).iceberg.partitionSpec.fields[0].transform == "hour" && jsondecode(terraform_data.table[0].input.table_metadata).iceberg.schemaV2.fields[0].name == "captured_at"
    error_message = "The module creates the table, partitioned by hour of captured_at"
  }

  assert {
    condition = (
      aws_kinesis_firehose_delivery_stream.this[0].kinesis_source_configuration[0].role_arn == var.table_writer_role_arn &&
      aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].role_arn == var.table_writer_role_arn &&
      aws_kinesis_firehose_delivery_stream.this[0].iceberg_configuration[0].s3_configuration[0].role_arn == var.table_writer_role_arn
    )
    error_message = "Firehose uses the supplied table writer role"
  }

  assert {
    condition     = aws_iam_role_policy.firehose[0].role == "test-writer" && aws_iam_role_policy.firehose[0].name == "test-cdc-dms-delivery"
    error_message = "The delivery policy is attached to the supplied role, named per cluster and pipeline"
  }

  assert {
    condition     = endswith(aws_cloudwatch_log_group.channel[0].name, "/dms/firehose")
    error_message = "The delivery log group is named after the method"
  }
}

run "firehose_alarms" {
  command = plan
  module {
    source = "./modules/cdc-kinesis-delivery"
  }

  variables {
    alarms = { enabled = true }
  }

  assert {
    condition     = toset(keys(aws_cloudwatch_metric_alarm.delivery)) == toset(["freshness", "failed-rows"])
    error_message = "Firehose alarms on freshness and failed rows; it has no dead-letter metric"
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.delivery["failed-rows"].namespace == "AWS/Firehose" && aws_cloudwatch_metric_alarm.delivery["failed-rows"].dimensions == tomap({ DeliveryStreamName = "test-cdc-dms" })
    error_message = "Firehose alarms use the AWS/Firehose metrics of the delivery stream"
  }
}

run "writer_role_must_be_a_role_arn" {
  command = plan
  module {
    source = "./modules/cdc-kinesis-delivery"
  }

  variables {
    table_writer_role_arn = "arn:aws:iam::123456789012:user/test-writer"
  }

  expect_failures = [var.table_writer_role_arn]
}

run "channel_needs_top_level_partition" {
  command = plan
  module {
    source = "./modules/cdc-kinesis-delivery"
  }

  variables {
    delivery_method         = "channel"
    schema_definition       = "{}"
    partition_source_column = "metadata.timestamp"
  }

  expect_failures = [var.partition_source_column]
}

# ----
# Delivery policy on the channel's service execution role (table_writer_role_arn). The role, its trust
# policy and any Lake Formation grants are managed outside this module.
# ----

data "aws_iam_policy_document" "channel" {
  count = local.use_channel ? 1 : 0

  statement {
    sid    = "ReadStream"
    effect = "Allow"
    actions = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamConsumer",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:ListShards",
      "kinesis:ListStreamConsumers",
      "kinesis:RegisterStreamConsumer",
      "kinesis:DeregisterStreamConsumer",
      "kinesis:SubscribeToShard",
    ]
    resources = [
      aws_kinesis_stream.this[0].arn,
      "${aws_kinesis_stream.this[0].arn}/consumer/*",
    ]
  }

  statement {
    sid    = "WriteTable"
    effect = "Allow"
    # The set AWS documents for streaming tables
    # (https://docs.aws.amazon.com/streams/latest/dev/data-delivery-iam.html); the service tags the tables
    # it creates, so TagResource is required
    actions = [
      "s3tables:CreateNamespace",
      "s3tables:CreateTable",
      "s3tables:GetNamespace",
      "s3tables:GetTable",
      "s3tables:GetTableBucket",
      "s3tables:GetTableData",
      "s3tables:GetTableEncryption",
      "s3tables:GetTableMetadataLocation",
      "s3tables:PutTableData",
      "s3tables:PutTableEncryption",
      "s3tables:PutTableRecordExpirationConfiguration",
      "s3tables:TagResource",
      "s3tables:UpdateTableMetadataLocation",
    ]
    resources = [
      var.table_bucket_arn,
      "${var.table_bucket_arn}/table/*",
    ]
  }

  statement {
    sid    = "ReadSchema"
    effect = "Allow"
    actions = [
      "glue:GetRegistry",
      "glue:GetSchema",
      "glue:GetSchemaByDefinition",
      "glue:GetSchemaVersion",
    ]
    resources = [
      aws_glue_registry.this[0].arn,
      aws_glue_schema.this[0].arn,
    ]
  }

  statement {
    sid       = "WriteDeadLetters"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.dlq[0].arn}/errors/*"]
  }

  statement {
    sid       = "ListDeadLetterBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:ListBucketMultipartUploads"]
    resources = [aws_s3_bucket.dlq[0].arn]
  }

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.channel[0].arn}:*"]
  }

  statement {
    sid       = "UseKey"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:GenerateDataKey*"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "channel" {
  count = local.use_channel ? 1 : 0

  name   = local.writer_policy_name
  role   = local.writer_role_name
  policy = data.aws_iam_policy_document.channel[0].json
}

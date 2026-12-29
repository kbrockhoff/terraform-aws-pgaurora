# ----
# Firehose delivery: a Lambda transform reshapes each stream record into one row, and Data Firehose
# writes the rows to the table through the account's S3 Tables catalog integration (s3tablescatalog).
# Used when records have no top-level timestamp, which a Kinesis channel needs to partition on (DMS).
# ----

locals {
  partition         = data.aws_partition.current.partition
  table_bucket_name = element(split("/", var.table_bucket_arn), 1)
  catalog_id        = "${local.account_id}:s3tablescatalog/${local.table_bucket_name}"
  catalog_arn       = "arn:${local.partition}:glue:${local.region}:${local.account_id}:catalog/s3tablescatalog/${local.table_bucket_name}"
  transform_name    = "${local.base_name}-transform"
  transform_logs    = "/aws/cdc/${var.name_prefix}/${var.pipeline}/transform"
}

data "aws_partition" "current" {}

# ---- record transform ----

data "archive_file" "transform" {
  count = local.use_firehose ? 1 : 0

  type        = "zip"
  output_path = "${path.module}/.build/${local.transform_name}.zip"

  source {
    content  = file(var.firehose.transform_source_path)
    filename = "transform.py"
  }
}

resource "aws_cloudwatch_log_group" "transform" {
  count = local.use_firehose ? 1 : 0

  name              = local.transform_logs
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(var.tags, {
    Name = local.transform_logs
  })
}

data "aws_iam_policy_document" "lambda_assume" {
  count = local.use_firehose ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "transform" {
  count = local.use_firehose ? 1 : 0

  name               = local.transform_name
  description        = "Record transform for the ${local.stream_name} Firehose delivery"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume[0].json

  tags = merge(var.tags, {
    Name = local.transform_name
  })
}

data "aws_iam_policy_document" "transform" {
  count = local.use_firehose ? 1 : 0

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.transform[0].arn}:*"]
  }
}

resource "aws_iam_role_policy" "transform" {
  count = local.use_firehose ? 1 : 0

  name   = "logs"
  role   = aws_iam_role.transform[0].id
  policy = data.aws_iam_policy_document.transform[0].json
}

resource "aws_lambda_function" "transform" {
  #checkov:skip=CKV_AWS_117:Pure record transform invoked by Firehose; it reaches no network resource, so it runs outside the VPC
  #checkov:skip=CKV_AWS_116:Firehose invokes it synchronously and sends failed records to the dead-letter bucket
  #checkov:skip=CKV_AWS_272:Code is generated from the module source; signing would need a signing profile the consumer owns
  #checkov:skip=CKV_AWS_173:No environment variables
  #checkov:skip=CKV_AWS_115:Concurrency follows the stream's shard count through Firehose
  count = local.use_firehose ? 1 : 0

  function_name    = local.transform_name
  description      = "Reshapes ${local.stream_name} records into raw table rows"
  role             = aws_iam_role.transform[0].arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "transform.handler"
  filename         = data.archive_file.transform[0].output_path
  source_code_hash = data.archive_file.transform[0].output_base64sha256
  timeout          = 60
  memory_size      = 256

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.transform[0].name
  }

  tracing_config {
    mode = "Active"
  }

  tags = merge(var.tags, {
    Name = local.transform_name
  })

  depends_on = [aws_iam_role_policy.transform]
}

# ---- delivery stream ----

resource "aws_cloudwatch_log_stream" "firehose" {
  count = local.use_firehose ? 1 : 0

  name           = "delivery"
  log_group_name = aws_cloudwatch_log_group.channel[0].name
}

data "aws_iam_policy_document" "firehose_assume" {
  count = local.use_firehose ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "firehose" {
  count = local.use_firehose ? 1 : 0

  name               = "${local.base_name}-firehose"
  description        = "Data Firehose delivering ${local.stream_name} to S3 Tables"
  assume_role_policy = data.aws_iam_policy_document.firehose_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-firehose"
  })
}

# https://docs.aws.amazon.com/firehose/latest/dev/controlling-access.html (Apache Iceberg Tables, S3 Tables)
data "aws_iam_policy_document" "firehose" {
  #checkov:skip=CKV_AWS_356:lakeformation:GetDataAccess has no resource-level support
  #checkov:skip=CKV_AWS_111:lakeformation:GetDataAccess has no resource-level support
  count = local.use_firehose ? 1 : 0

  statement {
    sid    = "ReadStream"
    effect = "Allow"
    actions = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:ListShards",
    ]
    resources = [aws_kinesis_stream.this[0].arn]
  }

  statement {
    sid       = "InvokeTransform"
    effect    = "Allow"
    actions   = ["lambda:GetFunctionConfiguration", "lambda:InvokeFunction"]
    resources = [aws_lambda_function.transform[0].arn, "${aws_lambda_function.transform[0].arn}:*"]
  }

  # The federated catalog of the table bucket
  statement {
    sid    = "Catalog"
    effect = "Allow"
    actions = [
      "glue:GetDatabase",
      "glue:GetDatabases",
      "glue:GetTable",
      "glue:GetTables",
      "glue:UpdateTable",
    ]
    resources = [
      "arn:${local.partition}:glue:${local.region}:${local.account_id}:catalog",
      "arn:${local.partition}:glue:${local.region}:${local.account_id}:catalog/s3tablescatalog",
      local.catalog_arn,
      "arn:${local.partition}:glue:${local.region}:${local.account_id}:database/s3tablescatalog/${local.table_bucket_name}/${var.namespace}",
      "arn:${local.partition}:glue:${local.region}:${local.account_id}:table/s3tablescatalog/${local.table_bucket_name}/${var.namespace}/${var.table_name}",
    ]
  }

  # Lake Formation vends table credentials in lake_formation mode; IAM mode uses the s3tables actions
  statement {
    sid       = "LakeFormationDataAccess"
    effect    = "Allow"
    actions   = ["lakeformation:GetDataAccess"]
    resources = ["*"]
  }

  statement {
    sid    = "WriteTable"
    effect = "Allow"
    actions = [
      "s3tables:GetNamespace",
      "s3tables:GetTable",
      "s3tables:GetTableBucket",
      "s3tables:GetTableData",
      "s3tables:GetTableMetadataLocation",
      "s3tables:PutTableData",
      "s3tables:UpdateTableMetadataLocation",
    ]
    resources = [var.table_bucket_arn, "${var.table_bucket_arn}/table/*"]
  }

  statement {
    sid    = "WriteFailedRecords"
    effect = "Allow"
    actions = [
      "s3:AbortMultipartUpload",
      "s3:GetBucketLocation",
      "s3:GetObject",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:PutObject",
    ]
    resources = [aws_s3_bucket.dlq[0].arn, "${aws_s3_bucket.dlq[0].arn}/*"]
  }

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.channel[0].arn}:*"]
  }

  statement {
    sid       = "UseKey"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:GenerateDataKey*"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "firehose" {
  count = local.use_firehose ? 1 : 0

  name   = "delivery"
  role   = aws_iam_role.firehose[0].id
  policy = data.aws_iam_policy_document.firehose[0].json
}

resource "aws_lakeformation_permissions" "firehose_database" {
  count = local.use_firehose && try(var.firehose.catalog_access, "") == "lake_formation" ? 1 : 0

  principal   = aws_iam_role.firehose[0].arn
  permissions = ["DESCRIBE"]

  database {
    catalog_id = local.catalog_id
    name       = var.namespace
  }

  depends_on = [terraform_data.table]
}

resource "aws_lakeformation_permissions" "firehose_table" {
  count = local.use_firehose && try(var.firehose.catalog_access, "") == "lake_formation" ? 1 : 0

  principal = aws_iam_role.firehose[0].arn
  # Lake Formation vends write credentials for a federated S3 Tables table only to a principal with ALL
  # on it ("Caller is required to have ALL permissions on the table"); with less, Firehose retries
  # GetDataAccess silently and never delivers
  permissions = ["ALL"]

  table {
    catalog_id    = local.catalog_id
    database_name = var.namespace
    name          = var.table_name
  }

  depends_on = [terraform_data.table]
}

resource "aws_kinesis_firehose_delivery_stream" "this" {
  #checkov:skip=CKV_AWS_240:A Kinesis-sourced delivery stream cannot set its own encryption; records stay encrypted with the module key in the stream, the table and the dead-letter bucket
  #checkov:skip=CKV_AWS_241:A Kinesis-sourced delivery stream cannot set its own encryption; records stay encrypted with the module key in the stream, the table and the dead-letter bucket
  count = local.use_firehose ? 1 : 0

  name        = local.base_name
  destination = "iceberg"

  kinesis_source_configuration {
    kinesis_stream_arn = aws_kinesis_stream.this[0].arn
    role_arn           = aws_iam_role.firehose[0].arn
  }

  iceberg_configuration {
    role_arn           = aws_iam_role.firehose[0].arn
    catalog_arn        = local.catalog_arn
    buffering_interval = var.data_freshness_seconds
    buffering_size     = 128
    retry_duration     = 3600
    s3_backup_mode     = "FailedDataOnly"

    destination_table_configuration {
      database_name          = var.namespace
      table_name             = var.table_name
      s3_error_output_prefix = "errors/"
    }

    processing_configuration {
      enabled = true

      processors {
        type = "Lambda"

        parameters {
          parameter_name  = "LambdaArn"
          parameter_value = "${aws_lambda_function.transform[0].arn}:$LATEST"
        }
      }
    }

    s3_configuration {
      role_arn            = aws_iam_role.firehose[0].arn
      bucket_arn          = aws_s3_bucket.dlq[0].arn
      error_output_prefix = "errors/"
      kms_key_arn         = var.kms_key_arn
    }

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.channel[0].name
      log_stream_name = aws_cloudwatch_log_stream.firehose[0].name
    }
  }

  tags = merge(local.data_tags, {
    Name = local.base_name
  })

  depends_on = [
    aws_iam_role_policy.firehose,
    aws_lakeformation_permissions.firehose_database,
    aws_lakeformation_permissions.firehose_table,
    terraform_data.table,
  ]
}

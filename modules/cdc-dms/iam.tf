# ----
# IAM: Secrets Manager access for the source endpoint, Kinesis access for the target endpoint, and
# the account-level roles DMS itself requires
# ----

data "aws_iam_policy_document" "dms_assume" {
  count = var.enabled ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type = "Service"
      # Secrets Manager access requires the regional service principal
      identifiers = ["dms.${local.dns_suffix}", "dms.${local.region}.${local.dns_suffix}"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "secrets_access" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-secrets"
  description        = "Lets DMS read the replication user's secret for ${var.name_prefix}"
  assume_role_policy = data.aws_iam_policy_document.dms_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-secrets"
  })
}

data "aws_iam_policy_document" "secrets_access" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "ReadReplicationSecret"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [var.source_database.secret_arn]
  }

  statement {
    sid       = "DecryptSecret"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "secrets_access" {
  count = var.enabled ? 1 : 0

  name   = "read-secret"
  role   = aws_iam_role.secrets_access[0].id
  policy = data.aws_iam_policy_document.secrets_access[0].json
}

resource "aws_iam_role" "kinesis_target" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-kinesis"
  description        = "Lets DMS write change records to the ${var.name_prefix} change stream"
  assume_role_policy = data.aws_iam_policy_document.dms_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-kinesis"
  })
}

data "aws_iam_policy_document" "kinesis_target" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "WriteStream"
    effect    = "Allow"
    actions   = ["kinesis:PutRecord", "kinesis:PutRecords", "kinesis:DescribeStream", "kinesis:DescribeStreamSummary"]
    resources = [module.delivery.stream_arn]
  }

  statement {
    sid       = "EncryptRecords"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "kinesis_target" {
  count = var.enabled ? 1 : 0

  name   = "write-stream"
  role   = aws_iam_role.kinesis_target[0].id
  policy = data.aws_iam_policy_document.kinesis_target[0].json
}

# Account-level roles with fixed names that DMS looks up itself. Only one copy can exist per account.
data "aws_iam_policy_document" "dms_service_assume" {
  count = var.enabled && var.replication.create_dms_service_roles ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dms.${local.dns_suffix}"]
    }
  }
}

resource "aws_iam_role" "dms_vpc" {
  count = var.enabled && var.replication.create_dms_service_roles ? 1 : 0

  name               = "dms-vpc-role"
  description        = "Account-level role DMS uses to manage replication instance networking"
  assume_role_policy = data.aws_iam_policy_document.dms_service_assume[0].json

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "dms_vpc" {
  count = var.enabled && var.replication.create_dms_service_roles ? 1 : 0

  role       = aws_iam_role.dms_vpc[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonDMSVPCManagementRole"
}

resource "aws_iam_role" "dms_cloudwatch_logs" {
  count = var.enabled && var.replication.create_dms_service_roles ? 1 : 0

  name               = "dms-cloudwatch-logs-role"
  description        = "Account-level role DMS uses to write task logs"
  assume_role_policy = data.aws_iam_policy_document.dms_service_assume[0].json

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "dms_cloudwatch_logs" {
  count = var.enabled && var.replication.create_dms_service_roles ? 1 : 0

  role       = aws_iam_role.dms_cloudwatch_logs[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonDMSCloudWatchLogsRole"
}

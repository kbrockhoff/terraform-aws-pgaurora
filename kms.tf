# ----
# Customer-managed KMS key for cluster storage, secrets, logs, Performance Insights and SNS (FR-012)
# ----

resource "aws_kms_key" "main" {
  count = var.enabled && var.encryption_config.create_kms_key ? 1 : 0

  description             = "Customer-managed key for the ${local.cluster_identifier} Aurora PostgreSQL cluster"
  deletion_window_in_days = local.env.kms_key_deletion_window_days
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy[0].json

  tags = merge(local.common_data_tags, {
    Name = "${local.name_prefix}-cmk"
  })
}

resource "aws_kms_alias" "main" {
  count = var.enabled && var.encryption_config.create_kms_key ? 1 : 0

  name          = "alias/${local.name_prefix}-cmk"
  target_key_id = aws_kms_key.main[0].key_id
}

locals {
  # Log groups this key may encrypt: cluster exports, the proxy, the password rotator and CDC pipelines
  kms_log_group_arns = concat([
    "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/rds/cluster/${local.cluster_identifier}/*",
    "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/rds/proxy/${local.name_prefix}-proxy",
    "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/lambda/${local.name_prefix}-pwrotator",
    # Only with a pipeline, so the key policy is unchanged when CDC is off (FR-001)
  ], local.cdc_pipeline == null ? [] : ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/cdc/${local.name_prefix}/*"])

  # Services the CDC pipelines use the key through, on behalf of principals in this account
  kms_cdc_via_services = local.cdc_pipeline == null ? [] : [
    for s in ["kinesis", "dms", "ecr", "s3", "s3tables"] : "${s}.${local.region}.${local.dns_suffix}"
  ]
}

data "aws_iam_policy_document" "kms_key_policy" {
  count = var.enabled && var.encryption_config.create_kms_key ? 1 : 0

  # The final snapshot is encrypted with this key and is unusable without it
  dynamic "statement" {
    for_each = local.effective_keep_final_snapshot ? [1] : []
    content {
      sid    = "DenyKeyDeletionWhileFinalSnapshotKept"
      effect = "Deny"
      principals {
        type        = "AWS"
        identifiers = ["*"]
      }
      actions   = ["kms:ScheduleKeyDeletion"]
      resources = ["*"]
    }
  }

  # Account administration through IAM
  statement {
    sid    = "EnableRootAccess"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [local.account_id]
    }
  }

  # RDS storage, Performance Insights and the managed master secret, used through RDS grants
  statement {
    sid    = "AllowUseThroughRDS"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions = [
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ListGrants",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["rds.${local.region}.${local.dns_suffix}"]
    }
  }

  # Lets RDS revoke the grants it created when resources are deleted
  statement {
    sid    = "AllowRDSGrantCleanup"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["kms:RevokeGrant", "kms:RetireGrant"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  # Password-user secrets and Data API / rotator reads of secrets
  statement {
    sid    = "AllowUseThroughSecretsManager"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions = [
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${local.region}.${local.dns_suffix}"]
    }
  }

  # CloudWatch Logs, limited to this module's log groups
  statement {
    sid    = "AllowCloudWatchLogs"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.${local.dns_suffix}"]
    }
    actions = [
      "kms:Decrypt*",
      "kms:Describe*",
      "kms:Encrypt*",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = local.kms_log_group_arns
    }
  }

  # CDC pipelines (FR-030): the change stream, DMS storage, cached images, the DLQ and the raw table,
  # each used through its service by roles in this account
  dynamic "statement" {
    for_each = length(local.kms_cdc_via_services) > 0 ? [1] : []
    content {
      sid    = "AllowUseThroughCDCServices"
      effect = "Allow"
      principals {
        type        = "AWS"
        identifiers = ["*"]
      }
      actions = [
        "kms:CreateGrant",
        "kms:Decrypt",
        "kms:DescribeKey",
        "kms:Encrypt",
        "kms:GenerateDataKey*",
        "kms:ReEncrypt*",
      ]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "kms:CallerAccount"
        values   = [local.account_id]
      }
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = local.kms_cdc_via_services
      }
    }
  }

  # S3 Tables maintenance (compaction, snapshot expiry) of the KMS-encrypted raw table
  dynamic "statement" {
    for_each = local.cdc_pipeline == null ? [] : [1]
    content {
      sid    = "AllowS3TablesMaintenance"
      effect = "Allow"
      principals {
        type        = "Service"
        identifiers = ["maintenance.s3tables.${local.dns_suffix}"]
      }
      actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [local.account_id]
      }
    }
  }

  # SNS server-side encryption of the alarm topic
  statement {
    sid    = "AllowSNS"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["sns.${local.dns_suffix}"]
    }
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }

  # CloudWatch alarms, RDS events and CDC pipeline events publish to the encrypted topic (FR-022)
  statement {
    sid    = "AllowAlarmAndEventPublishers"
    effect = "Allow"
    principals {
      type = "Service"
      identifiers = concat(
        [
          "cloudwatch.${local.dns_suffix}",
          "events.rds.${local.dns_suffix}",
        ],
        local.cdc_event_publishers,
      )
    }
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# ----
# IAM: the task role (writes the stream), the execution role (pulls the image, reads the secret,
# writes logs) and the scheduler role (forces the weekly redeploy)
# ----

data "aws_iam_policy_document" "ecs_tasks_assume" {
  count = var.enabled ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.${local.dns_suffix}"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "task" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-task"
  description        = "Debezium Server for ${var.name_prefix}: writes change records to the stream"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-task"
  })
}

data "aws_iam_policy_document" "task" {
  count = var.enabled ? 1 : 0

  statement {
    sid    = "WriteStream"
    effect = "Allow"
    actions = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:ListShards",
      "kinesis:PutRecord",
      "kinesis:PutRecords",
    ]
    resources = [module.delivery.stream_arn]
  }

  statement {
    sid       = "EncryptRecords"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "task" {
  count = var.enabled ? 1 : 0

  name   = "write-stream"
  role   = aws_iam_role.task[0].id
  policy = data.aws_iam_policy_document.task[0].json
}

resource "aws_iam_role" "execution" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-execution"
  description        = "ECS agent for the ${var.name_prefix} Debezium task: image pull, secret and logs"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-execution"
  })
}

data "aws_iam_policy_document" "execution" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "EcrToken"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # Pulls through the cache: the first pull creates the repository and imports the image
  statement {
    sid    = "PullThroughCache"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:BatchImportUpstreamImage",
      "ecr:CreateRepository",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = ["arn:${local.partition}:ecr:${local.region}:${local.account_id}:repository/${local.repository_prefix}/*"]
  }

  statement {
    sid       = "ReadReplicationSecret"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.source_database.secret_arn]
  }

  statement {
    sid       = "DecryptSecretAndImage"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.this[0].arn}:*"]
  }
}

resource "aws_iam_role_policy" "execution" {
  count = var.enabled ? 1 : 0

  name   = "pull-and-start"
  role   = aws_iam_role.execution[0].id
  policy = data.aws_iam_policy_document.execution[0].json
}

data "aws_iam_policy_document" "scheduler_assume" {
  count = var.enabled ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.${local.dns_suffix}"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-redeploy"
  description        = "Forces a new deployment of the ${var.name_prefix} Debezium service on a schedule"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-redeploy"
  })
}

data "aws_iam_policy_document" "scheduler" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "RedeployService"
    effect    = "Allow"
    actions   = ["ecs:UpdateService"]
    resources = [aws_ecs_service.this[0].id]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  count = var.enabled ? 1 : 0

  name   = "redeploy"
  role   = aws_iam_role.scheduler[0].id
  policy = data.aws_iam_policy_document.scheduler[0].json
}

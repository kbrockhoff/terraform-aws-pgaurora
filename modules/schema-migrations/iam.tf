# ----
# IAM (FR-018, FR-020): the execution role (pulls the image, writes logs), the task role (connects as
# the migrator, reads bundles, writes results and snapshots), the pipeline role (GitHub OIDC: uploads
# bundles, starts and watches runs) and the scheduler role (drift checks). Every policy is an
# aws_iam_policy_document; the only "*" resource is ecr:GetAuthorizationToken.
# ----

locals {
  task_definition_family_arn = "arn:${local.partition}:ecs:${local.region}:${local.account_id}:task-definition/${local.base_name}"
  bucket_arn                 = "arn:${local.partition}:s3:::${local.bucket_name}"
  log_group_arn              = "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${local.log_group_name}"
  config_parameter_arn       = "arn:${local.partition}:ssm:${local.region}:${local.account_id}:parameter${local.config_parameter_name}"
}

# ----
# Execution role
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
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:ecs:${local.region}:${local.account_id}:*"]
    }
  }
}

resource "aws_iam_role" "execution" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-execution"
  description        = "Starts the ${var.name_prefix} ${var.instance_name} migration runner: pulls the image, writes logs"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume[0].json

  tags = merge(local.tags, {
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
  dynamic "statement" {
    for_each = local.use_pull_through ? [1] : []
    content {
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
  }

  # A private ECR mirror (runner.image_uri): pull only, from that one repository. Images outside ECR
  # need no grant here.
  dynamic "statement" {
    for_each = local.mirror_repository_arn != null ? [1] : []
    content {
      sid    = "PullMirror"
      effect = "Allow"
      actions = [
        "ecr:BatchCheckLayerAvailability",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer",
      ]
      resources = [local.mirror_repository_arn]
    }
  }


  statement {
    sid       = "DecryptCachedImage"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ecr.${local.region}.${local.dns_suffix}"]
    }
  }

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_group_arn}:*"]
  }
}

resource "aws_iam_role_policy" "execution" {
  count = var.enabled ? 1 : 0

  name   = "pull-and-log"
  role   = aws_iam_role.execution[0].id
  policy = data.aws_iam_policy_document.execution[0].json
}

# ----
# Task role
# ----

resource "aws_iam_role" "task" {
  count = var.enabled ? 1 : 0

  name               = "${local.base_name}-task"
  description        = "The ${var.name_prefix} ${var.instance_name} migration runner: connects as ${var.database.migrator_username}"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume[0].json

  tags = merge(local.tags, {
    Name = "${local.base_name}-task"
  })
}

data "aws_iam_policy_document" "task" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "ConnectAsMigrator"
    effect    = "Allow"
    actions   = ["rds-db:connect"]
    resources = [var.database.migrator_connect_arn]
  }

  statement {
    sid       = "ReadBundles"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/bundles/*"]
  }

  statement {
    sid       = "WriteResultsAndSnapshots"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${local.bucket_arn}/runs/*", "${local.bucket_arn}/snapshots/*"]
  }

  # Lets a missing snapshots/latest.sql return 404 instead of 403
  statement {
    sid       = "ListSnapshots"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["snapshots/*"]
    }
  }

  statement {
    sid       = "BucketEncryption"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${local.region}.${local.dns_suffix}"]
    }
  }
}

resource "aws_iam_role_policy" "task" {
  count = var.enabled ? 1 : 0

  name   = "migrate"
  role   = aws_iam_role.task[0].id
  policy = data.aws_iam_policy_document.task[0].json
}

# ----
# Pipeline role (GitHub Actions OIDC)
# ----

data "aws_iam_policy_document" "pipeline_assume" {
  count = var.enabled && var.pipeline_identity.create_role ? 1 : 0
  #checkov:skip=CKV_AWS_358:sub is required and validated as repo:<org>/<repo>:<claim> (no bare wildcard), with aud and job_workflow_ref; checkov misreads list values passed through a module variable

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.pipeline_identity.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.pipeline_identity.subjects
    }
    # Only the module's released shared workflow may use the role
    dynamic "condition" {
      for_each = length(var.pipeline_identity.workflow_refs) > 0 ? [1] : []
      content {
        test     = "StringLike"
        variable = "token.actions.githubusercontent.com:job_workflow_ref"
        values   = var.pipeline_identity.workflow_refs
      }
    }
    dynamic "condition" {
      for_each = length(var.pipeline_identity.repository_ids) > 0 ? [1] : []
      content {
        test     = "StringEquals"
        variable = "token.actions.githubusercontent.com:repository_id"
        values   = var.pipeline_identity.repository_ids
      }
    }
  }
}

resource "aws_iam_role" "pipeline" {
  count = var.enabled && var.pipeline_identity.create_role ? 1 : 0

  name                 = "${local.base_name}-pipeline"
  description          = "GitHub Actions runs ${var.name_prefix} ${var.instance_name} schema migrations through the shared workflow"
  assume_role_policy   = data.aws_iam_policy_document.pipeline_assume[0].json
  max_session_duration = var.pipeline_identity.max_session_duration

  tags = merge(local.tags, {
    Name = "${local.base_name}-pipeline"
  })

  lifecycle {
    precondition {
      condition     = var.pipeline_identity.max_session_duration >= local.duration_seconds.run + 600
      error_message = "pipeline_identity.max_session_duration must be at least the run timeout plus 10 minutes."
    }
  }
}

# Also exposed as pipeline_policy_json, to attach to an existing role
data "aws_iam_policy_document" "pipeline" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "ReadRunConfiguration"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [local.config_parameter_arn]
  }

  statement {
    sid       = "UploadBundles"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/bundles/*"]
  }

  statement {
    sid       = "ReadResults"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/runs/*", "${local.bucket_arn}/snapshots/*"]
  }

  statement {
    sid       = "BucketEncryption"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${local.region}.${local.dns_suffix}"]
    }
  }

  statement {
    sid       = "RunMigrationTask"
    effect    = "Allow"
    actions   = ["ecs:RunTask"]
    resources = ["${local.task_definition_family_arn}:*"]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.ecs_cluster_arn]
    }
  }

  # No interactive shell into the runner, even though RunTask overrides cannot be restricted otherwise
  statement {
    sid       = "NoExecuteCommand"
    effect    = "Deny"
    actions   = ["ecs:RunTask"]
    resources = ["*"]
    condition {
      test     = "Bool"
      variable = "ecs:enable-execute-command"
      values   = ["true"]
    }
  }

  # The task definition's tags are copied to the task (RunTask --propagate-tags TASK_DEFINITION)
  statement {
    sid       = "TagMigrationTask"
    effect    = "Allow"
    actions   = ["ecs:TagResource"]
    resources = ["arn:${local.partition}:ecs:${local.region}:${local.account_id}:task/*"]
    condition {
      test     = "StringEquals"
      variable = "ecs:CreateAction"
      values   = ["RunTask"]
    }
  }

  statement {
    sid       = "WatchMigrationTask"
    effect    = "Allow"
    actions   = ["ecs:DescribeTasks"]
    resources = ["arn:${local.partition}:ecs:${local.region}:${local.account_id}:task/*"]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.ecs_cluster_arn]
    }
  }

  # Only this instance's tasks, even on a shared cluster
  statement {
    sid       = "StopMigrationTask"
    effect    = "Allow"
    actions   = ["ecs:StopTask"]
    resources = ["arn:${local.partition}:ecs:${local.region}:${local.account_id}:task/*"]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.ecs_cluster_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.instance_tag_key}"
      values   = [local.instance_tag_value]
    }
  }

  statement {
    sid       = "PassRunnerRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.task[0].arn, aws_iam_role.execution[0].arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid       = "ReadRunLogs"
    effect    = "Allow"
    actions   = ["logs:FilterLogEvents", "logs:GetLogEvents"]
    resources = [local.log_group_arn, "${local.log_group_arn}:*"]
  }
}

resource "aws_iam_role_policy" "pipeline" {
  count = var.enabled && var.pipeline_identity.create_role ? 1 : 0

  name   = "run-migrations"
  role   = aws_iam_role.pipeline[0].id
  policy = data.aws_iam_policy_document.pipeline[0].json
}

# ----
# Scheduler role (drift checks)
# ----

data "aws_iam_policy_document" "scheduler_assume" {
  count = var.enabled && var.drift_check.schedule != null ? 1 : 0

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
  count = var.enabled && var.drift_check.schedule != null ? 1 : 0

  name               = "${local.base_name}-drift"
  description        = "Starts the ${var.name_prefix} ${var.instance_name} schema drift check on a schedule"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume[0].json

  tags = merge(local.tags, {
    Name = "${local.base_name}-drift"
  })
}

data "aws_iam_policy_document" "scheduler" {
  count = var.enabled && var.drift_check.schedule != null ? 1 : 0

  statement {
    sid       = "RunDriftCheck"
    effect    = "Allow"
    actions   = ["ecs:RunTask"]
    resources = [local.task_definition_family_arn, "${local.task_definition_family_arn}:*"]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.ecs_cluster_arn]
    }
  }

  statement {
    sid       = "PassRunnerRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.task[0].arn, aws_iam_role.execution[0].arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "scheduler" {
  count = var.enabled && var.drift_check.schedule != null ? 1 : 0

  name   = "run-drift-check"
  role   = aws_iam_role.scheduler[0].id
  policy = data.aws_iam_policy_document.scheduler[0].json
}

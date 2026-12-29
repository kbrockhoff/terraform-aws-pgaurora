# ----
# Schema migrations (modules/schema-migrations). Every instance is named <name_prefix>-<instance>-migrate;
# its security group (Name tag <name_prefix>-*), log group (/aws/rds/cluster/<cluster>/...) and alarm
# (<name_prefix>-*) are already covered by the network and main policies.
# ----

locals {
  schema_migrations_enabled = var.enabled && var.schema_migrations_enabled
  sm_name                   = "${var.name_prefix}-*-migrate"
}

data "aws_iam_policy_document" "schema_migrations" {
  #checkov:skip=CKV_AWS_356:ECR registry settings, ECS task definition reads and ssm:DescribeParameters have no resource-level support
  #checkov:skip=CKV_AWS_111:Metric filter writes are scoped to the run log groups by ARN
  count = local.schema_migrations_enabled ? 1 : 0

  statement {
    sid    = "MigrationsGlobal"
    effect = "Allow"
    actions = [
      "ecr:CreatePullThroughCacheRule",
      "ecr:CreateRepositoryCreationTemplate",
      "ecr:DeletePullThroughCacheRule",
      "ecr:DeleteRepositoryCreationTemplate",
      "ecr:DescribePullThroughCacheRules",
      "ecr:DescribeRepositoryCreationTemplates",
      "ecr:UpdatePullThroughCacheRule",
      "ecr:UpdateRepositoryCreationTemplate",
      "ecs:DeregisterTaskDefinition",
      "ecs:DescribeTaskDefinition",
      "logs:DescribeMetricFilters",
      "ssm:DescribeParameters",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "EcsClusterAndTaskDefinition"
    effect = "Allow"
    actions = [
      "ecs:CreateCluster",
      "ecs:DeleteCluster",
      "ecs:DescribeClusters",
      "ecs:ListTagsForResource",
      "ecs:PutClusterCapacityProviders",
      "ecs:RegisterTaskDefinition",
      "ecs:TagResource",
      "ecs:UntagResource",
      "ecs:UpdateCluster",
    ]
    resources = [
      "${local.ecs_arn}:cluster/${local.sm_name}",
      "${local.ecs_arn}:task-definition/${local.sm_name}:*",
    ]
  }

  statement {
    sid    = "ArtifactBucket"
    effect = "Allow"
    actions = [
      "s3:CreateBucket",
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:GetAccelerateConfiguration",
      "s3:GetBucketAcl",
      "s3:GetBucketCORS",
      "s3:GetBucketLogging",
      "s3:GetBucketObjectLockConfiguration",
      "s3:GetBucketOwnershipControls",
      "s3:GetBucketPolicy",
      "s3:GetBucketPublicAccessBlock",
      "s3:GetBucketRequestPayment",
      "s3:GetBucketTagging",
      "s3:GetBucketVersioning",
      "s3:GetBucketWebsite",
      "s3:GetEncryptionConfiguration",
      "s3:GetLifecycleConfiguration",
      "s3:GetReplicationConfiguration",
      "s3:ListBucket",
      "s3:ListBucketVersions",
      "s3:ListTagsForResource",
      "s3:PutBucketAcl",
      "s3:PutBucketObjectLockConfiguration",
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketTagging",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
    ]
    resources = ["arn:${var.partition}:s3:::${local.sm_name}-*"]
  }

  # force_destroy (Baseline environment types) empties the bucket before deleting it
  statement {
    sid       = "ArtifactBucketEmpty"
    effect    = "Allow"
    actions   = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
    resources = ["arn:${var.partition}:s3:::${local.sm_name}-*/*"]
  }

  statement {
    sid    = "RunConfigurationParameter"
    effect = "Allow"
    actions = [
      "ssm:AddTagsToResource",
      "ssm:DeleteParameter",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:ListTagsForResource",
      "ssm:PutParameter",
      "ssm:RemoveTagsFromResource",
    ]
    resources = ["arn:${var.partition}:ssm:${var.region}:${var.account_id}:parameter/${var.name_prefix}/schema-migrations/*"]
  }

  statement {
    sid       = "RunMetricFilters"
    effect    = "Allow"
    actions   = ["logs:DeleteMetricFilter", "logs:PutMetricFilter"]
    resources = ["${local.logs_arn}:/aws/rds/cluster/*/schema-migrations/*"]
  }

  # Log groups of instances whose cluster ID is not name_prefix (the main policy covers the rest)
  statement {
    sid    = "RunLogGroups"
    effect = "Allow"
    actions = [
      "logs:AssociateKmsKey",
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:DeleteRetentionPolicy",
      "logs:DisassociateKmsKey",
      "logs:ListTagsForResource",
      "logs:PutRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
    ]
    resources = ["${local.logs_arn}:/aws/rds/cluster/*/schema-migrations/*"]
  }

  statement {
    sid    = "DriftSchedule"
    effect = "Allow"
    actions = [
      "scheduler:CreateSchedule",
      "scheduler:DeleteSchedule",
      "scheduler:GetSchedule",
      "scheduler:UpdateSchedule",
    ]
    resources = ["arn:${var.partition}:scheduler:${var.region}:${var.account_id}:schedule/default/${local.sm_name}-drift"]
  }

  statement {
    sid    = "IamMigrationRoles"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:ListRolePolicies",
      "iam:ListRoleTags",
      "iam:PutRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
    ]
    resources = ["${local.iam_arn}:role/${local.sm_name}-*"]
  }

  statement {
    sid       = "IamPassRoleToEcsTasks"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.sm_name}-execution", "${local.iam_arn}:role/${local.sm_name}-task"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid       = "IamPassRoleToScheduler"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.sm_name}-drift"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["scheduler.amazonaws.com"]
    }
  }

  statement {
    sid       = "IamPassRoleToEcr"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.sm_name}-ecr"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecr.amazonaws.com"]
    }
  }

  statement {
    sid       = "IamEcsServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["${local.iam_arn}:role/aws-service-role/ecs.amazonaws.com/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["ecs.amazonaws.com"]
    }
  }
}

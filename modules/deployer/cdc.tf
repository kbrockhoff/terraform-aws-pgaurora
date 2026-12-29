# ----
# Change data capture pipelines (cdc_config.mode = dms or debezium). The cluster-side settings of
# every CDC mode (parameters, replication user, publication, ingress rules, alarms) are covered by
# the main, database, network and iam policies.
# ----

# ---- cdc-common: Kinesis stream and channel, schema registry, S3 Tables, dead-letter bucket and
# CDC log groups. Each mode policy carries its own delivery roles (Debezium: channel; DMS: Firehose
# and its record transform). ----

data "aws_iam_policy_document" "cdc_common" {
  #checkov:skip=CKV_AWS_356:Cloud Control, kinesis:DescribeLimits and ec2:Describe* have no resource-level support
  #checkov:skip=CKV_AWS_111:Channel ARNs carry a generated ID, so channel writes are scoped to the account and region
  count = local.cdc_enabled ? 1 : 0

  # The awscc provider manages the Kinesis channel through Cloud Control with the caller's credentials
  statement {
    sid    = "CdcGlobal"
    effect = "Allow"
    actions = [
      "cloudformation:CreateResource",
      "cloudformation:DeleteResource",
      "cloudformation:GetResource",
      "cloudformation:GetResourceRequestStatus",
      "cloudformation:UpdateResource",
      "kinesis:DescribeLimits",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "KinesisStreams"
    effect = "Allow"
    actions = [
      "kinesis:AddTagsToStream",
      "kinesis:CreateStream",
      "kinesis:DecreaseStreamRetentionPeriod",
      "kinesis:DeleteResourcePolicy",
      "kinesis:DeleteStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetResourcePolicy",
      "kinesis:IncreaseStreamRetentionPeriod",
      "kinesis:ListTagsForResource",
      "kinesis:ListTagsForStream",
      "kinesis:PutResourcePolicy",
      "kinesis:RemoveTagsFromStream",
      "kinesis:StartStreamEncryption",
      "kinesis:StopStreamEncryption",
      "kinesis:TagResource",
      "kinesis:UntagResource",
      "kinesis:UpdateStreamMode",
    ]
    resources = [for n in local.cdc_base_names : "${local.kinesis_arn}:stream/${n}"]
  }

  statement {
    sid    = "KinesisChannels"
    effect = "Allow"
    actions = [
      "kinesis:AssociateStreamsWithChannel",
      "kinesis:CreateChannel",
      "kinesis:DeleteChannel",
      "kinesis:DescribeChannel",
      "kinesis:ListTagsForResource",
      "kinesis:TagResource",
      "kinesis:UntagResource",
      "kinesis:UpdateChannel",
    ]
    resources = concat(
      ["${local.kinesis_arn}:channel/*"],
      [for n in local.cdc_base_names : "${local.kinesis_arn}:stream/${n}"],
    )
  }

  statement {
    sid    = "GlueSchemaRegistry"
    effect = "Allow"
    actions = [
      "glue:CreateRegistry",
      "glue:CreateSchema",
      "glue:DeleteRegistry",
      "glue:DeleteSchema",
      "glue:GetRegistry",
      "glue:GetSchema",
      "glue:GetSchemaVersion",
      "glue:GetTags",
      "glue:RegisterSchemaVersion",
      "glue:TagResource",
      "glue:UntagResource",
      "glue:UpdateRegistry",
      "glue:UpdateSchema",
    ]
    resources = flatten([for n in local.cdc_base_names : [
      "${local.glue_arn}:registry/${n}",
      "${local.glue_arn}:schema/${n}/*",
    ]])
  }

  # Namespace setup, the Firehose table (DMS) and the optional table removal on destroy
  # (table-lifecycle.sh). CreateTable with metadata and encryption needs PutTableData and
  # PutTableEncryption.
  statement {
    sid    = "S3TablesNamespace"
    effect = "Allow"
    actions = [
      "s3tables:CreateNamespace",
      "s3tables:CreateTable",
      "s3tables:DeleteNamespace",
      "s3tables:DeleteTable",
      "s3tables:GetNamespace",
      "s3tables:GetTable",
      "s3tables:PutTableData",
      "s3tables:PutTableEncryption",
    ]
    resources = flatten([for b in local.cdc_table_bucket_arns : [b, "${b}/table/*"]])
  }

  # Dead-letter bucket: <prefix>-cdc-<mode>-dlq-<suffix>; force_destroy empties it on destroy
  statement {
    sid    = "DeadLetterBucket"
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
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketTagging",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [for n in local.cdc_base_names : "arn:${var.partition}:s3:::${n}-dlq-*"]
  }

  statement {
    sid       = "DeadLetterObjects"
    effect    = "Allow"
    actions   = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
    resources = [for n in local.cdc_base_names : "arn:${var.partition}:s3:::${n}-dlq-*/*"]
  }

  # /aws/cdc/<prefix>/<pipeline>/<channel|firehose|transform> and /aws/cdc/<prefix>/debezium, plus
  # the Firehose delivery log stream
  statement {
    sid    = "CdcLogGroups"
    effect = "Allow"
    actions = [
      "logs:AssociateKmsKey",
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:DeleteLogGroup",
      "logs:DeleteLogStream",
      "logs:DeleteRetentionPolicy",
      "logs:DescribeLogStreams",
      "logs:DisassociateKmsKey",
      "logs:ListTagsForResource",
      "logs:PutRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
    ]
    resources = [
      "${local.logs_arn}:/aws/cdc/${var.name_prefix}/*",
    ]
  }

  # Kinesis, S3, S3 Tables and ECR encrypt with the module key through the caller's grants
  statement {
    sid    = "KmsUseThroughCdcServices"
    effect = "Allow"
    actions = [
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
    ]
    resources = ["${local.kms_arn}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "dms.${var.region}.amazonaws.com",
        "ecr.${var.region}.amazonaws.com",
        "kinesis.${var.region}.amazonaws.com",
        "s3.${var.region}.amazonaws.com",
        "s3tables.${var.region}.amazonaws.com",
      ]
    }
  }
}

# ---- cdc-dms: replication instance, task, endpoints, certificate, subnet group, event
# subscriptions, the Firehose delivery with its record transform, and their roles ----

data "aws_iam_policy_document" "cdc_dms" {
  #checkov:skip=CKV_AWS_356:dms:Describe* and the Lake Formation grant actions have no resource-level support
  #checkov:skip=CKV_AWS_111:DMS instance, task, endpoint and certificate ARNs carry generated IDs, so writes are scoped to the account and region
  count = local.cdc_dms ? 1 : 0

  statement {
    sid    = "DmsDescribe"
    effect = "Allow"
    actions = [
      "dms:DescribeCertificates",
      "dms:DescribeConnections",
      "dms:DescribeEndpoints",
      "dms:DescribeEventSubscriptions",
      "dms:DescribeReplicationInstances",
      "dms:DescribeReplicationSubnetGroups",
      "dms:DescribeReplicationTasks",
      "lakeformation:GetDataLakeSettings",
      "lakeformation:GrantPermissions",
      "lakeformation:ListPermissions",
      "lakeformation:RevokePermissions",
    ]
    resources = ["*"]
  }

  # Lake Formation reads the raw table's catalog entries when granting the Firehose role on them
  statement {
    sid    = "GlueS3TablesCatalog"
    effect = "Allow"
    actions = [
      "glue:GetCatalog",
      "glue:GetDatabase",
      "glue:GetTable",
    ]
    resources = concat(
      ["${local.glue_arn}:catalog", "${local.glue_arn}:catalog/s3tablescatalog"],
      flatten([for b in local.cdc_table_bucket_names : [
        "${local.glue_arn}:catalog/s3tablescatalog/${b}",
        "${local.glue_arn}:database/s3tablescatalog/${b}/*",
        "${local.glue_arn}:table/s3tablescatalog/${b}/*/*",
      ]]),
    )
  }

  statement {
    sid    = "Firehose"
    effect = "Allow"
    actions = [
      "firehose:CreateDeliveryStream",
      "firehose:DeleteDeliveryStream",
      "firehose:DescribeDeliveryStream",
      "firehose:ListTagsForDeliveryStream",
      "firehose:TagDeliveryStream",
      "firehose:UntagDeliveryStream",
      "firehose:UpdateDestination",
    ]
    resources = ["arn:${var.partition}:firehose:${var.region}:${var.account_id}:deliverystream/${local.cdc_dms_name}"]
  }

  statement {
    sid    = "LambdaTransform"
    effect = "Allow"
    actions = [
      "lambda:CreateFunction",
      "lambda:DeleteFunction",
      "lambda:GetFunction",
      "lambda:GetFunctionCodeSigningConfig",
      "lambda:GetFunctionConfiguration",
      "lambda:GetRuntimeManagementConfig",
      "lambda:ListTags",
      "lambda:ListVersionsByFunction",
      "lambda:TagResource",
      "lambda:UntagResource",
      "lambda:UpdateFunctionCode",
      "lambda:UpdateFunctionConfiguration",
    ]
    resources = ["arn:${var.partition}:lambda:${var.region}:${var.account_id}:function:${local.cdc_dms_name}-transform"]
  }

  # Instance, task, endpoint and certificate ARNs carry IDs DMS generates
  statement {
    sid    = "DmsResources"
    effect = "Allow"
    actions = [
      "dms:AddTagsToResource",
      "dms:CreateEndpoint",
      "dms:CreateReplicationInstance",
      "dms:CreateReplicationTask",
      "dms:DeleteCertificate",
      "dms:DeleteEndpoint",
      "dms:DeleteReplicationInstance",
      "dms:DeleteReplicationTask",
      "dms:ImportCertificate",
      "dms:ListTagsForResource",
      "dms:ModifyEndpoint",
      "dms:ModifyReplicationInstance",
      "dms:ModifyReplicationTask",
      "dms:RemoveTagsFromResource",
      "dms:StartReplicationTask",
      "dms:StopReplicationTask",
      "dms:TestConnection",
    ]
    resources = [
      "${local.dms_arn}:cert:*",
      "${local.dms_arn}:endpoint:*",
      "${local.dms_arn}:rep:*",
      "${local.dms_arn}:subgrp:${local.cdc_dms_name}",
      "${local.dms_arn}:task:*",
    ]
  }

  statement {
    sid    = "DmsSubnetGroupAndEvents"
    effect = "Allow"
    actions = [
      "dms:AddTagsToResource",
      "dms:CreateEventSubscription",
      "dms:CreateReplicationSubnetGroup",
      "dms:DeleteEventSubscription",
      "dms:DeleteReplicationSubnetGroup",
      "dms:ListTagsForResource",
      "dms:ModifyEventSubscription",
      "dms:ModifyReplicationSubnetGroup",
      "dms:RemoveTagsFromResource",
    ]
    resources = [
      "${local.dms_arn}:subgrp:${local.cdc_dms_name}",
      "${local.dms_arn}:es:${local.cdc_dms_name}-*",
    ]
  }

  # The module's secret and Kinesis roles, plus the account-level roles DMS requires by name
  # (created only when cdc_config.dms.create_dms_service_roles is true)
  statement {
    sid    = "IamDmsRoles"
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
    ]
    resources = [
      "${local.iam_arn}:role/${local.cdc_dms_name}-firehose",
      "${local.iam_arn}:role/${local.cdc_dms_name}-kinesis",
      "${local.iam_arn}:role/${local.cdc_dms_name}-secrets",
      "${local.iam_arn}:role/${local.cdc_dms_name}-transform",
      "${local.iam_arn}:role/dms-cloudwatch-logs-role",
      "${local.iam_arn}:role/dms-vpc-role",
    ]
  }

  statement {
    sid    = "IamDmsServiceRolePolicies"
    effect = "Allow"
    actions = [
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
    ]
    resources = [
      "${local.iam_arn}:role/dms-cloudwatch-logs-role",
      "${local.iam_arn}:role/dms-vpc-role",
    ]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = local.dms_service_role_policy_arns
    }
  }

  statement {
    sid     = "IamPassRoleToDms"
    effect  = "Allow"
    actions = ["iam:PassRole"]
    resources = [
      "${local.iam_arn}:role/${local.cdc_dms_name}-kinesis",
      "${local.iam_arn}:role/${local.cdc_dms_name}-secrets",
      "${local.iam_arn}:role/dms-cloudwatch-logs-role",
      "${local.iam_arn}:role/dms-vpc-role",
    ]
    condition {
      test     = "StringLike"
      variable = "iam:PassedToService"
      values   = ["dms.amazonaws.com", "dms.${var.region}.amazonaws.com"]
    }
  }
  # The delivery roles of the shared delivery submodule
  statement {
    sid       = "IamPassRoleToFirehose"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.cdc_dms_name}-firehose"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["firehose.amazonaws.com"]
    }
  }

  statement {
    sid       = "IamPassRoleToLambda"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.cdc_dms_name}-transform"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
  }
}

# ---- cdc-debezium: ECS cluster, service and task definitions, ECR pull-through cache, redeploy
# schedule, task-failure rule and their roles ----

data "aws_iam_policy_document" "cdc_debezium" {
  #checkov:skip=CKV_AWS_356:ECR registry settings and ECS task definition reads have no resource-level support
  count = local.cdc_debezium ? 1 : 0

  statement {
    sid    = "DebeziumGlobal"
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
    ]
    resources = ["*"]
  }

  statement {
    sid    = "EcsCluster"
    effect = "Allow"
    actions = [
      "ecs:CreateCluster",
      "ecs:DeleteCluster",
      "ecs:DescribeClusters",
      "ecs:PutClusterCapacityProviders",
      "ecs:UpdateCluster",
    ]
    resources = ["${local.ecs_arn}:cluster/${local.cdc_dbz_name}"]
  }

  statement {
    sid    = "EcsService"
    effect = "Allow"
    actions = [
      "ecs:CreateService",
      "ecs:DeleteService",
      "ecs:DescribeServiceDeployments",
      "ecs:DescribeServices",
      "ecs:ListServiceDeployments",
      "ecs:UpdateService",
    ]
    resources = [
      "${local.ecs_arn}:service/${local.cdc_dbz_name}/${local.cdc_dbz_name}",
      "${local.ecs_arn}:service-deployment/${local.cdc_dbz_name}/${local.cdc_dbz_name}/*",
    ]
  }

  statement {
    sid    = "EcsTaskDefinitionAndTags"
    effect = "Allow"
    actions = [
      "ecs:ListTagsForResource",
      "ecs:RegisterTaskDefinition",
      "ecs:TagResource",
      "ecs:UntagResource",
    ]
    resources = [
      "${local.ecs_arn}:cluster/${local.cdc_dbz_name}",
      "${local.ecs_arn}:service/${local.cdc_dbz_name}/${local.cdc_dbz_name}",
      "${local.ecs_arn}:task-definition/${local.cdc_dbz_name}:*",
    ]
  }

  statement {
    sid    = "Scheduler"
    effect = "Allow"
    actions = [
      "scheduler:CreateSchedule",
      "scheduler:DeleteSchedule",
      "scheduler:GetSchedule",
      "scheduler:UpdateSchedule",
    ]
    resources = ["arn:${var.partition}:scheduler:${var.region}:${var.account_id}:schedule/default/${local.cdc_dbz_name}-redeploy"]
  }

  statement {
    sid    = "EventsRule"
    effect = "Allow"
    actions = [
      "events:DeleteRule",
      "events:DescribeRule",
      "events:ListTagsForResource",
      "events:ListTargetsByRule",
      "events:PutRule",
      "events:PutTargets",
      "events:RemoveTargets",
      "events:TagResource",
      "events:UntagResource",
    ]
    resources = ["arn:${var.partition}:events:${var.region}:${var.account_id}:rule/${local.cdc_dbz_name}-task-failed"]
  }

  statement {
    sid    = "IamDebeziumRoles"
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
    ]
    resources = [
      "${local.iam_arn}:role/${local.cdc_dbz_name}-channel",
      "${local.iam_arn}:role/${local.cdc_dbz_name}-ecr",
      "${local.iam_arn}:role/${local.cdc_dbz_name}-execution",
      "${local.iam_arn}:role/${local.cdc_dbz_name}-redeploy",
      "${local.iam_arn}:role/${local.cdc_dbz_name}-task",
    ]
  }

  statement {
    sid       = "IamPassRoleToEcr"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.cdc_dbz_name}-ecr"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecr.amazonaws.com"]
    }
  }

  statement {
    sid     = "IamPassRoleToEcsTasks"
    effect  = "Allow"
    actions = ["iam:PassRole"]
    resources = [
      "${local.iam_arn}:role/${local.cdc_dbz_name}-execution",
      "${local.iam_arn}:role/${local.cdc_dbz_name}-task",
    ]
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
    resources = ["${local.iam_arn}:role/${local.cdc_dbz_name}-redeploy"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["scheduler.amazonaws.com"]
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
  # The Kinesis channel role (shared delivery submodule)
  statement {
    sid       = "IamPassRoleToKinesis"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.cdc_dbz_name}-channel"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["kinesis.amazonaws.com"]
    }
  }
}

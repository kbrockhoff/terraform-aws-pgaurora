# ----
# Least privilege permissions to provision and deprovision the parent module's resources:
# the Aurora cluster, the password-rotator stack and the proxy submodule.
# Terraform state backend access is granted by terraform-aws-cicdrole, not here.
# ----

# ---- main: identity, pricing, KMS, logs, alarms, notifications, secrets ----

data "aws_iam_policy_document" "main" {
  count = var.enabled ? 1 : 0

  statement {
    sid       = "CallerIdentity"
    effect    = "Allow"
    actions   = ["sts:GetCallerIdentity"]
    resources = ["*"]
  }

  statement {
    sid    = "PricingRead"
    effect = "Allow"
    actions = [
      "freetier:GetAccountPlanState",
      "pricing:GetAttributeValues",
      "pricing:GetProducts",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "ReadGlobal"
    effect = "Allow"
    actions = [
      "kms:ListAliases",
      "logs:DescribeLogGroups",
      "secretsmanager:GetRandomPassword",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "KmsCreate"
    effect    = "Allow"
    actions   = ["kms:CreateKey", "kms:TagResource"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Name"
      values   = ["${var.name_prefix}-cmk"]
    }
  }

  statement {
    sid    = "KmsKeyManagement"
    effect = "Allow"
    actions = [
      "kms:CancelKeyDeletion",
      "kms:DescribeKey",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:EnableKey",
      "kms:EnableKeyRotation",
      "kms:GetKeyPolicy",
      "kms:GetKeyRotationStatus",
      "kms:ListResourceTags",
      "kms:PutKeyPolicy",
      "kms:ScheduleKeyDeletion",
      "kms:TagResource",
      "kms:UntagResource",
      "kms:UpdateKeyDescription",
    ]
    resources = ["${local.kms_arn}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.name_prefix}-cmk"]
    }
  }

  statement {
    sid       = "KmsAliasManagement"
    effect    = "Allow"
    actions   = ["kms:CreateAlias", "kms:DeleteAlias", "kms:UpdateAlias"]
    resources = ["${local.kms_arn}:alias/${var.name_prefix}-cmk", "${local.kms_arn}:key/*"]
  }

  # RDS, Secrets Manager and CloudWatch Logs use the caller's grants to encrypt the cluster, the managed
  # master secret, password-user secrets and log groups, and the Data API decrypts the master secret
  statement {
    sid    = "KmsUseThroughServices"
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
        "logs.${var.region}.amazonaws.com",
        "rds.${var.region}.amazonaws.com",
        "secretsmanager.${var.region}.amazonaws.com",
      ]
    }
  }

  statement {
    sid    = "LogGroupManagement"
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
    resources = [
      "${local.logs_arn}:/aws/rds/cluster/${local.cluster_identifier}/*",
      "${local.logs_arn}:/aws/rds/proxy/${var.name_prefix}-proxy",
      "${local.logs_arn}:/aws/rds/proxy/${var.name_prefix}-proxy:*",
      "${local.logs_arn}:/aws/lambda/${local.rotator_name}",
      "${local.logs_arn}:/aws/lambda/${local.rotator_name}:*",
    ]
  }

  statement {
    sid    = "AlarmManagement"
    effect = "Allow"
    actions = [
      "cloudwatch:DeleteAlarms",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListTagsForResource",
      "cloudwatch:PutMetricAlarm",
      "cloudwatch:TagResource",
      "cloudwatch:UntagResource",
    ]
    resources = ["arn:${var.partition}:cloudwatch:${var.region}:${var.account_id}:alarm:${var.name_prefix}-*"]
  }

  statement {
    sid    = "TopicManagement"
    effect = "Allow"
    actions = [
      "sns:CreateTopic",
      "sns:DeleteTopic",
      "sns:GetTopicAttributes",
      "sns:ListTagsForResource",
      "sns:SetTopicAttributes",
      "sns:TagResource",
      "sns:UntagResource",
    ]
    resources = ["arn:${var.partition}:sns:${var.region}:${var.account_id}:${var.name_prefix}-alarms"]
  }

  # Password-user secrets the module creates
  statement {
    sid    = "SecretManagement"
    effect = "Allow"
    actions = [
      "secretsmanager:CancelRotateSecret",
      "secretsmanager:CreateSecret",
      "secretsmanager:DeleteSecret",
      "secretsmanager:DescribeSecret",
      "secretsmanager:GetResourcePolicy",
      "secretsmanager:GetSecretValue",
      "secretsmanager:ListSecretVersionIds",
      "secretsmanager:PutSecretValue",
      "secretsmanager:RotateSecret",
      "secretsmanager:TagResource",
      "secretsmanager:UntagResource",
      "secretsmanager:UpdateSecret",
    ]
    resources = ["${local.secret_arn}:${var.name_prefix}/users/*"]
  }

  # The RDS-managed master secret (rds!cluster-<id>), which RDS creates with the caller's permissions.
  # Creation can only add a new secret; every other action needs the tag RDS sets to the cluster ARN.
  statement {
    sid       = "MasterSecretCreate"
    effect    = "Allow"
    actions   = ["secretsmanager:CreateSecret", "secretsmanager:TagResource"]
    resources = ["${local.secret_arn}:rds!cluster-*"]
  }

  statement {
    sid    = "MasterSecret"
    effect = "Allow"
    actions = [
      "secretsmanager:CancelRotateSecret",
      "secretsmanager:DeleteSecret",
      "secretsmanager:DescribeSecret",
      "secretsmanager:GetResourcePolicy",
      "secretsmanager:GetSecretValue",
      "secretsmanager:ListSecretVersionIds",
      "secretsmanager:PutSecretValue",
      "secretsmanager:RotateSecret",
      "secretsmanager:UntagResource",
      "secretsmanager:UpdateSecret",
    ]
    resources = ["${local.secret_arn}:rds!cluster-*"]
    condition {
      test     = "StringEquals"
      variable = "secretsmanager:ResourceTag/aws:rds:primaryDBClusterArn"
      values   = ["${local.rds_arn}:cluster:${local.cluster_identifier}"]
    }
  }

  # RotateSecret invokes the rotation function with the caller's permissions
  statement {
    sid       = "RotatorInvoke"
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = ["arn:${var.partition}:lambda:${var.region}:${var.account_id}:function:${local.rotator_name}"]
  }
}

# ---- database: cluster, instances, parameter groups, events, Data API, proxy ----

data "aws_iam_policy_document" "database" {
  #checkov:skip=CKV_AWS_356:rds:CreateDBProxy accepts only "*" (gated on the Name request tag); the Describe actions have no resource-level support
  count = var.enabled ? 1 : 0

  statement {
    sid    = "RdsDescribe"
    effect = "Allow"
    actions = [
      "rds:DescribeDBEngineVersions",
      "rds:DescribeEvents",
      "rds:DescribeGlobalClusters",
      "rds:DescribeOrderableDBInstanceOptions",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "RdsCluster"
    effect = "Allow"
    actions = [
      "rds:AddTagsToResource",
      "rds:CreateDBCluster",
      "rds:CreateDBClusterSnapshot",
      "rds:DeleteDBCluster",
      "rds:DescribeDBClusterSnapshots",
      "rds:DescribeDBClusters",
      "rds:DisableHttpEndpoint",
      "rds:EnableHttpEndpoint",
      "rds:ListTagsForResource",
      "rds:ModifyDBCluster",
      "rds:RemoveTagsFromResource",
      "rds:RestoreDBClusterFromSnapshot",
    ]
    resources = [
      "${local.rds_arn}:cluster:${local.cluster_identifier}",
      "${local.rds_arn}:cluster-pg:${var.name_prefix}-*",
      "${local.rds_arn}:subgrp:${var.name_prefix}",
      "${local.rds_arn}:cluster-snapshot:${local.cluster_identifier}-final-*",
    ]
  }

  # Source snapshots for restore may have any name, including snapshots shared from other accounts
  statement {
    sid       = "RdsSnapshotRead"
    effect    = "Allow"
    actions   = ["rds:DescribeDBClusterSnapshots", "rds:RestoreDBClusterFromSnapshot"]
    resources = ["arn:${var.partition}:rds:${var.region}:*:cluster-snapshot:*"]
  }

  statement {
    sid    = "RdsInstances"
    effect = "Allow"
    actions = [
      "rds:AddTagsToResource",
      "rds:CreateDBInstance",
      "rds:DeleteDBInstance",
      "rds:DescribeDBInstances",
      "rds:ListTagsForResource",
      "rds:ModifyDBInstance",
      "rds:RebootDBInstance",
      "rds:RemoveTagsFromResource",
    ]
    resources = [
      "${local.rds_arn}:db:${var.name_prefix}-*",
      "${local.rds_arn}:cluster:${local.cluster_identifier}",
      "${local.rds_arn}:pg:${var.name_prefix}-*",
      "${local.rds_arn}:subgrp:${var.name_prefix}",
    ]
  }

  statement {
    sid    = "RdsParameterAndSubnetGroups"
    effect = "Allow"
    actions = [
      "rds:AddTagsToResource",
      "rds:CreateDBClusterParameterGroup",
      "rds:CreateDBParameterGroup",
      "rds:CreateDBSubnetGroup",
      "rds:DeleteDBClusterParameterGroup",
      "rds:DeleteDBParameterGroup",
      "rds:DeleteDBSubnetGroup",
      "rds:DescribeDBClusterParameterGroups",
      "rds:DescribeDBClusterParameters",
      "rds:DescribeDBParameterGroups",
      "rds:DescribeDBParameters",
      "rds:DescribeDBSubnetGroups",
      "rds:ListTagsForResource",
      "rds:ModifyDBClusterParameterGroup",
      "rds:ModifyDBParameterGroup",
      "rds:ModifyDBSubnetGroup",
      "rds:RemoveTagsFromResource",
      "rds:ResetDBClusterParameterGroup",
      "rds:ResetDBParameterGroup",
    ]
    resources = [
      "${local.rds_arn}:cluster-pg:${var.name_prefix}-*",
      "${local.rds_arn}:pg:${var.name_prefix}-*",
      "${local.rds_arn}:subgrp:${var.name_prefix}",
    ]
  }

  statement {
    sid    = "RdsEventSubscriptions"
    effect = "Allow"
    actions = [
      "rds:AddSourceIdentifierToSubscription",
      "rds:AddTagsToResource",
      "rds:CreateEventSubscription",
      "rds:DeleteEventSubscription",
      "rds:DescribeEventSubscriptions",
      "rds:ListTagsForResource",
      "rds:ModifyEventSubscription",
      "rds:RemoveSourceIdentifierFromSubscription",
      "rds:RemoveTagsFromResource",
    ]
    resources = ["${local.rds_arn}:es:${var.name_prefix}-*"]
  }

  # Initial SQL setup runs through the Data API against this cluster only
  statement {
    sid       = "DataApi"
    effect    = "Allow"
    actions   = ["rds-data:BatchExecuteStatement", "rds-data:ExecuteStatement"]
    resources = ["${local.rds_arn}:cluster:${local.cluster_identifier}"]
  }

  # Proxy ARNs carry AWS-generated IDs (prx-..., prx-tg-..., prx-endpoint-...), so they are scoped to
  # the account and region; CreateDBProxy only accepts "*" and is gated on the Name tag
  statement {
    sid       = "RdsProxyCreate"
    effect    = "Allow"
    actions   = ["rds:CreateDBProxy"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Name"
      values   = ["${var.name_prefix}-proxy"]
    }
  }

  # Describe calls are authorized against the db-proxy:* wildcard, not the proxy, so they cannot be
  # tag-scoped; they are read-only
  statement {
    sid    = "RdsProxyDescribe"
    effect = "Allow"
    actions = [
      "rds:DescribeDBProxies",
      "rds:DescribeDBProxyEndpoints",
      "rds:DescribeDBProxyTargetGroups",
      "rds:DescribeDBProxyTargets",
    ]
    resources = [
      "${local.rds_arn}:db-proxy:*",
      "${local.rds_arn}:db-proxy-endpoint:*",
      "${local.rds_arn}:target-group:*",
    ]
  }

  # Existing proxy and endpoint ARNs carry AWS-generated IDs, so they are scoped by the Name tag
  statement {
    sid    = "RdsProxy"
    effect = "Allow"
    actions = [
      "rds:AddTagsToResource",
      "rds:CreateDBProxyEndpoint",
      "rds:DeleteDBProxy",
      "rds:DeregisterDBProxyTargets",
      "rds:ListTagsForResource",
      "rds:ModifyDBProxy",
      "rds:ModifyDBProxyTargetGroup",
      "rds:RegisterDBProxyTargets",
      "rds:RemoveTagsFromResource",
    ]
    resources = ["${local.rds_arn}:db-proxy:*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.name_prefix}-proxy"]
    }
  }

  statement {
    sid       = "RdsProxyEndpointCreate"
    effect    = "Allow"
    actions   = ["rds:AddTagsToResource", "rds:CreateDBProxyEndpoint"]
    resources = ["${local.rds_arn}:db-proxy-endpoint:*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Name"
      values   = ["${var.name_prefix}-proxy-ro"]
    }
  }

  statement {
    sid    = "RdsProxyEndpoint"
    effect = "Allow"
    actions = [
      "rds:AddTagsToResource",
      "rds:DeleteDBProxyEndpoint",
      "rds:ListTagsForResource",
      "rds:ModifyDBProxyEndpoint",
      "rds:RemoveTagsFromResource",
    ]
    resources = ["${local.rds_arn}:db-proxy-endpoint:*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.name_prefix}-proxy-ro"]
    }
  }

  # Target groups are untagged; these actions also require the tag-scoped proxy above
  statement {
    sid    = "RdsProxyTargets"
    effect = "Allow"
    actions = [
      "rds:DeregisterDBProxyTargets",
      "rds:ModifyDBProxyTargetGroup",
      "rds:RegisterDBProxyTargets",
    ]
    resources = [
      "${local.rds_arn}:target-group:*",
      "${local.rds_arn}:cluster:${local.cluster_identifier}",
      "${local.rds_arn}:db:${var.name_prefix}-*",
    ]
  }
}

# ---- network: security groups, rotator ENI cleanup, password-rotator stack ----

data "aws_iam_policy_document" "network" {
  #checkov:skip=CKV_AWS_356:ec2:Describe* and cloudformation:ListStacks have no resource-level support
  count = var.enabled ? 1 : 0

  statement {
    sid    = "NetworkDescribe"
    effect = "Allow"
    actions = [
      "cloudformation:ListStacks",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeRouteTables",
      "ec2:DescribeSecurityGroupRules",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets",
      "ec2:DescribeTags",
      "ec2:DescribeVpcAttribute",
      "ec2:DescribeVpcs",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "Ec2CreateSecurityGroupInVpc"
    effect    = "Allow"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["${local.ec2_arn}:vpc/*"]
  }

  statement {
    sid       = "Ec2CreateSecurityGroup"
    effect    = "Allow"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["${local.ec2_arn}:security-group/*"]
    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/Name"
      values   = ["${var.name_prefix}-*"]
    }
  }

  statement {
    sid    = "Ec2ManageSecurityGroup"
    effect = "Allow"
    actions = [
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:CreateTags",
      "ec2:DeleteSecurityGroup",
      "ec2:DeleteTags",
      "ec2:ModifySecurityGroupRules",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
    ]
    resources = ["${local.ec2_arn}:security-group/*"]
    condition {
      test     = "StringLike"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.name_prefix}-*"]
    }
  }

  # Rule ARNs are generated, and the rules carry no Name tag
  statement {
    sid    = "Ec2SecurityGroupRules"
    effect = "Allow"
    actions = [
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:CreateTags",
      "ec2:DeleteTags",
      "ec2:ModifySecurityGroupRules",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
    ]
    resources = ["${local.ec2_arn}:security-group-rule/*"]
  }

  statement {
    sid       = "Ec2TagOnCreate"
    effect    = "Allow"
    actions   = ["ec2:CreateTags"]
    resources = ["${local.ec2_arn}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["AuthorizeSecurityGroupEgress", "AuthorizeSecurityGroupIngress", "CreateSecurityGroup"]
    }
  }

  # Lambda ENIs left behind by the rotation function block security group deletion; the provider
  # removes them while deleting the group. Scoped to the cluster VPC, and omitted without one.
  dynamic "statement" {
    for_each = local.vpc_id != "" ? [local.vpc_id] : []
    content {
      sid       = "Ec2RotatorEniCleanup"
      effect    = "Allow"
      actions   = ["ec2:DeleteNetworkInterface", "ec2:DetachNetworkInterface"]
      resources = ["${local.ec2_arn}:network-interface/*"]
      condition {
        test     = "ArnEquals"
        variable = "ec2:Vpc"
        values   = ["${local.ec2_arn}:vpc/${statement.value}"]
      }
    }
  }


  statement {
    sid    = "RotatorStack"
    effect = "Allow"
    actions = [
      "cloudformation:CreateChangeSet",
      "cloudformation:DeleteStack",
      "cloudformation:DescribeChangeSet",
      "cloudformation:DescribeStackEvents",
      "cloudformation:DescribeStacks",
      "cloudformation:ExecuteChangeSet",
      "cloudformation:GetTemplate",
      "cloudformation:TagResource",
      "cloudformation:UntagResource",
    ]
    resources = [
      "arn:${var.partition}:cloudformation:${var.region}:${var.account_id}:stack/${local.rotator_stack_name}/*",
      "arn:${var.partition}:cloudformation:${var.region}:${var.account_id}:stack/${local.rotator_sar_stack_name}/*",
      "arn:${var.partition}:cloudformation:${var.region}:aws:transform/Serverless-2016-10-31",
    ]
  }

  # Application code is staged by the Serverless Application Repository in its own buckets
  statement {
    sid       = "RotatorCode"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["arn:${var.partition}:s3:::awsserverlessrepo-changesets*"]
  }

  # CloudFormation creates the function with the caller's permissions
  statement {
    sid    = "RotatorFunction"
    effect = "Allow"
    actions = [
      "lambda:AddPermission",
      "lambda:CreateFunction",
      "lambda:DeleteFunction",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:GetPolicy",
      "lambda:ListTags",
      "lambda:RemovePermission",
      "lambda:TagResource",
      "lambda:UntagResource",
      "lambda:UpdateFunctionCode",
      "lambda:UpdateFunctionConfiguration",
    ]
    resources = ["arn:${var.partition}:lambda:${var.region}:${var.account_id}:function:${local.rotator_name}"]
  }
}

# ---- iam: roles the module creates (monitoring, proxy) and the rotator stack's role ----

data "aws_iam_policy_document" "iam" {
  count = var.enabled ? 1 : 0

  # Exact role names; never a name_prefix wildcard, which would match the cicdrole role itself
  statement {
    sid    = "IamRoles"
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
    resources = [
      "${local.iam_arn}:role/${local.monitoring_role_name}",
      "${local.iam_arn}:role/${local.proxy_role_name}",
    ]
  }

  # The rotator stack's role, created by CloudFormation with the caller's permissions: only roles
  # carrying this module's rotator tag, or a create/tag request that sets it
  statement {
    sid       = "IamRotatorRoleCreate"
    effect    = "Allow"
    actions   = ["iam:CreateRole", "iam:TagRole"]
    resources = ["${local.iam_arn}:role/${local.rotator_role_pattern}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.rotator_tag_key}"
      values   = [local.rotator_name]
    }
  }

  statement {
    sid    = "IamRotatorRole"
    effect = "Allow"
    actions = [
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
    resources = ["${local.iam_arn}:role/${local.rotator_role_pattern}"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.rotator_tag_key}"
      values   = [local.rotator_name]
    }
  }

  statement {
    sid       = "IamRolePolicyAttachments"
    effect    = "Allow"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["${local.iam_arn}:role/${local.monitoring_role_name}"]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = local.attachable_policy_arns
    }
  }

  statement {
    sid       = "IamRotatorRolePolicyAttachments"
    effect    = "Allow"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["${local.iam_arn}:role/${local.rotator_role_pattern}"]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = local.attachable_policy_arns
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.rotator_tag_key}"
      values   = [local.rotator_name]
    }
  }

  statement {
    sid     = "IamPassRoleToRds"
    effect  = "Allow"
    actions = ["iam:PassRole"]
    resources = [
      "${local.iam_arn}:role/${local.monitoring_role_name}",
      "${local.iam_arn}:role/${local.proxy_role_name}",
    ]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["monitoring.rds.amazonaws.com", "rds.amazonaws.com"]
    }
  }

  # iam:PassRole does not evaluate resource tags. Passing is limited to Lambda, and to the rotator
  # function when Lambda supplies the associated resource; the deployer can create no other function.
  statement {
    sid       = "IamPassRoleToRotator"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.rotator_role_pattern}"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "ArnEqualsIfExists"
      variable = "iam:AssociatedResourceArn"
      values   = ["arn:${var.partition}:lambda:${var.region}:${var.account_id}:function:${local.rotator_name}"]
    }
  }

  statement {
    sid       = "IamRdsServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["${local.iam_arn}:role/aws-service-role/rds.amazonaws.com/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["rds.amazonaws.com"]
    }
  }

  statement {
    sid    = "RotatorApplication"
    effect = "Allow"
    actions = [
      "serverlessrepo:CreateCloudFormationChangeSet",
      "serverlessrepo:CreateCloudFormationTemplate",
      "serverlessrepo:GetApplication",
      "serverlessrepo:GetCloudFormationTemplate",
    ]
    resources = [local.rotator_application_arn]
  }
}

resource "aws_iam_policy" "this" {
  for_each = local.policy_documents

  name        = "${local.policy_name_prefix}-${each.key}"
  description = "Least privilege permissions for CI/CD to deploy the ${local.module_short_name} module (${each.key})"
  policy      = each.value

  tags = merge(var.tags, {
    Name = "${local.policy_name_prefix}-${each.key}"
  })
}

# Optional attachment, e.g. to the role created by terraform-aws-cicdrole
resource "aws_iam_role_policy_attachment" "this" {
  for_each = local.attach_to_role ? aws_iam_policy.this : {}

  role       = var.iam_role_name
  policy_arn = each.value.arn
}

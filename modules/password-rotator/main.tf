# ----
# Password rotation function for password users (FR-019c), deployed from the
# Serverless Application Repository instead of vendored rotation code.
# ----

data "aws_partition" "current" {}
data "aws_region" "current" {}

resource "aws_security_group" "rotator" {
  #checkov:skip=CKV2_AWS_5:Attached to the rotation Lambda function through the Serverless Application Repository stack parameters
  count = var.enabled ? 1 : 0

  name        = "${var.name_prefix}-pwrotator"
  description = "Password rotation function for ${var.name_prefix}"
  vpc_id      = local.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-pwrotator"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# The database port is reachable only on the cluster security group, never the VPC CIDR
resource "aws_vpc_security_group_egress_rule" "database" {
  count = var.enabled ? 1 : 0

  security_group_id            = aws_security_group.rotator[0].id
  description                  = "PostgreSQL to the Aurora cluster"
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
  referenced_security_group_id = var.cluster_security_group_id

  tags = var.tags
}

resource "aws_vpc_security_group_egress_rule" "secretsmanager" {
  #checkov:skip=CKV_AWS_382:Defaults to 0.0.0.0/0 on 443 only, for the VPC's Secrets Manager endpoint or the public one through NAT
  count = var.enabled ? length(local.secretsmanager_egress_cidr_blocks) : 0

  security_group_id = aws_security_group.rotator[0].id
  description       = "HTTPS to the Secrets Manager API"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = local.secretsmanager_egress_cidr_blocks[count.index]

  tags = var.tags
}

resource "aws_cloudwatch_log_group" "rotator" {
  #checkov:skip=CKV_AWS_338:Retention follows the environment defaults (log_retention_days); set 365 or more for compliance workloads
  count = var.enabled ? 1 : 0

  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(var.tags, {
    Name = "/aws/lambda/${local.function_name}"
  })
}

resource "aws_serverlessapplicationrepository_cloudformation_stack" "rotator" {
  count = var.enabled ? 1 : 0

  # The Serverless Application Repository prefixes the stack name with "serverlessrepo-"
  name             = local.function_name
  application_id   = local.application_id
  semantic_version = var.application_version
  capabilities     = ["CAPABILITY_IAM", "CAPABILITY_RESOURCE_POLICY"]

  parameters = {
    endpoint              = "https://secretsmanager.${data.aws_region.current.region}.${data.aws_partition.current.dns_suffix}"
    functionName          = local.function_name
    vpcSubnetIds          = join(",", local.subnet_ids)
    vpcSecurityGroupIds   = aws_security_group.rotator[0].id
    kmsKeyArn             = var.kms_key_arn
    masterSecretArn       = var.master_secret_arn
    masterSecretKmsKeyArn = var.kms_key_arn
    # Letters and digits only: DMS rejects secrets whose password holds some punctuation (; . : + { }
    # are documented, and the rotation application's full set fails too)
    excludePunctuation = local.exclude_punctuation
  }

  # CloudFormation copies stack tags to the role it generates. The deployer policy scopes the
  # rotator role by this tag, because the generated role name is truncated and unpredictable.
  tags = merge(var.tags, {
    "pgaurora:rotator" = local.function_name
  })

  depends_on = [
    aws_cloudwatch_log_group.rotator,
  ]

  lifecycle {
    precondition {
      condition     = local.application_id != null
      error_message = "The password rotator is available only in the commercial AWS partition (GovCloud pending confirmation; China unsupported)."
    }
  }
}

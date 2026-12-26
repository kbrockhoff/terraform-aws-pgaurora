# ----
# Proxy role: IAM authentication from proxy to database (default_auth_scheme = IAM_AUTH),
# so the only permission is rds-db:connect for the listed users. No secrets, no KMS.
# ----

data "aws_partition" "current" {}
data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  # Proxy resource ID (prx-...) from the proxy ARN, for client rds-db:connect grants
  proxy_resource_id = var.enabled ? element(split(":", aws_db_proxy.main[0].arn), 6) : ""
  client_connect_arns = {
    for name in var.iam_user_names :
    name => "arn:${data.aws_partition.current.partition}:rds-db:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:dbuser:${local.proxy_resource_id}/${name}"
  }
}

data "aws_iam_policy_document" "assume" {
  count = var.enabled ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["rds.${data.aws_partition.current.dns_suffix}"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

data "aws_iam_policy_document" "connect" {
  count = var.enabled ? 1 : 0

  statement {
    sid     = "ConnectAsListedUsers"
    effect  = "Allow"
    actions = ["rds-db:connect"]
    resources = [
      for name in var.iam_user_names :
      "arn:${data.aws_partition.current.partition}:rds-db:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:dbuser:${var.cluster_resource_id}/${name}"
    ]
  }
}

resource "aws_iam_role" "proxy" {
  count = var.enabled ? 1 : 0

  name               = "${var.name_prefix}-proxy"
  description        = "RDS Proxy for ${var.cluster_id}"
  assume_role_policy = data.aws_iam_policy_document.assume[0].json

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-proxy"
  })
}

resource "aws_iam_role_policy" "connect" {
  count = var.enabled ? 1 : 0

  name   = "rds-db-connect"
  role   = aws_iam_role.proxy[0].id
  policy = data.aws_iam_policy_document.connect[0].json
}

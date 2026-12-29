# ----
# Runner security group (FR-011, Security NFR). No ingress. Egress: PostgreSQL to the cluster, and
# HTTPS to AWS APIs (S3, ECR, CloudWatch Logs, STS) through the VPC's endpoints or NAT. The module
# creates no VPC endpoints. network.api_egress narrows the HTTPS destinations.
# ----

resource "aws_security_group" "runner" {
  count = var.enabled ? 1 : 0
  #checkov:skip=CKV2_AWS_5:Attached to each task at run time (ecs run-task, from the run configuration parameter), not in Terraform

  name        = local.base_name
  description = "Schema migration runner tasks for ${var.name_prefix} (${var.instance_name})"
  vpc_id      = local.vpc_id

  tags = merge(local.tags, {
    Name = local.base_name
  })

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = !var.enabled || length(local.subnet_ids) >= 1
      error_message = "No subnets for the runner: tag subnets in the VPC <networktags_name> = nonroutable, or set network.subnet_ids."
    }
  }
}

resource "aws_vpc_security_group_egress_rule" "to_cluster" {
  count = var.enabled ? 1 : 0

  security_group_id            = aws_security_group.runner[0].id
  description                  = "PostgreSQL to the target cluster"
  ip_protocol                  = "tcp"
  from_port                    = var.database.port
  to_port                      = var.database.port
  referenced_security_group_id = var.database.security_group_id

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "to_aws_apis_prefix_list" {
  for_each = var.enabled ? toset(var.network.api_egress.prefix_list_ids) : toset([])

  security_group_id = aws_security_group.runner[0].id
  description       = "HTTPS to AWS APIs (${each.value})"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = each.value

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "to_aws_apis_cidr" {
  for_each = var.enabled ? toset(var.network.api_egress.cidr_blocks) : toset([])

  security_group_id = aws_security_group.runner[0].id
  description       = "HTTPS to AWS APIs (${each.value})"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "to_aws_apis_any" {
  #checkov:skip=CKV_AWS_382:HTTPS only, to AWS APIs through the VPC's endpoints or NAT; narrow it with network.api_egress
  count = var.enabled && local.api_egress_open ? 1 : 0

  security_group_id = aws_security_group.runner[0].id
  description       = "HTTPS to AWS APIs through the VPC endpoints or NAT"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "cluster_from_runner" {
  count = var.enabled && var.cluster_ingress ? 1 : 0

  security_group_id            = var.database.security_group_id
  description                  = "PostgreSQL from the ${var.name_prefix} ${var.instance_name} migration runner"
  ip_protocol                  = "tcp"
  from_port                    = var.database.port
  to_port                      = var.database.port
  referenced_security_group_id = aws_security_group.runner[0].id

  tags = local.tags
}
